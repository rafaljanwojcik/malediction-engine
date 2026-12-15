-- Lesson chapter 0: The table (S244). Tabletop Simulator itself, before any
-- rule: look around, zoom, pick a piece up and put it down, read a card, roll
-- the die, press a prompt button. Played on the real table at Start the Game
-- (the decks are unpacked; nothing is on the battlefield yet).
--
-- What the engine cannot observe, and how each step completes instead:
--   look around -- the camera is not readable from Lua; the human's POINTER
--                  is (Player.getPointerPosition): it must travel 30 inches.
--   zoom        -- not observable at all: the step ends after 8 s (or Skip).
--   read a card -- Alt is not observable; the step ends after the pointer
--                  rests on the card for 1.5 s (onObjectHover).
-- The die roll uses a practice waiter (Combat.await_player_roll, the same
-- waiter a combat roll arms) with the result forced to 20.
-- The button step presses the real Start the Game prompt (setup_ready).
--
-- 🔴 One do-block: the build shares one top-level local budget.

do
    local L = Lesson
    local H = Lesson.H

    L.LOOK_TRAVEL = 30
    L.ZOOM_DWELL_S = 8
    L.READ_DWELL_S = 0.6
    L.PRACTICE_ROLL = 20

    ---Where the die goes in the "pick up and put down" step: 4 inches from
    ---where it lies, toward the table centre.
    function H.die_spot(ctx)
        local die = H.die(L.SEAT)
        if die == nil then
            return nil
        end
        if ctx and ctx.die_spot then
            return ctx.die_spot
        end
        local x, z = 0, 0
        pcall(function()
            local p = die.getPosition()
            x, z = p.x or p[1], p.z or p[3]
        end)
        local len = math.sqrt(x * x + z * z)
        local spot = { x, z }
        if len > 1e-6 then
            spot = { x - x / len * 4, z - z / len * 4 }
        end
        if ctx then
            ctx.die_spot = spot
        end
        return spot
    end

    ---The die's {x, z} now.
    function H.die_xz()
        local die = H.die(L.SEAT)
        if die == nil then
            return nil
        end
        local out = nil
        pcall(function()
            local p = die.getPosition()
            out = { p.x or p[1], p.z or p[3] }
        end)
        return out
    end

    ---The human's seeker card object's GUID.
    function H.seeker_card_guid()
        local name = State.players and State.players[L.SEAT] and State.players[L.SEAT].seeker_card
        local o = H.card_obj and H.card_obj(L.SEAT, name) or nil
        if o == nil then
            return nil
        end
        local ok, g = pcall(function()
            return o.getGUID()
        end)
        return ok and g or nil
    end

    local function die_is(detail)
        return detail.guid ~= nil and detail.guid == H.die_guid(L.SEAT)
    end

    L.define_chapter({
        index = 0,
        written = true,
        expects = { "setup_ready" },
        steps = {
            {
                id = "look",
                title = "Look around",
                caption = "Hold the right mouse button and move the mouse to turn the view.\n"
                    .. "W, A, S and D move you across the table. Press Next to go on.",
                say = "Look around. Hold the right mouse button and move the mouse to turn the view. The W, A, S and "
                    .. "D keys move you across the table. Press Next when you are ready.",
                ff = false,
                input = "rdrag",
                confirm = "free",
                camera = function()
                    return H.overview(34, 60)
                end,
                on_enter = function()
                    L._ptr_travel = 0
                    L._ptr_last = nil
                end,
                do_it = function()
                    L._ptr_travel = L.LOOK_TRAVEL
                end,
            },
            {
                id = "zoom",
                title = "Zoom",
                caption = "Roll the mouse wheel to zoom in and out.",
                say = "Roll the mouse wheel to zoom in and out.",
                ff = false,
                input = "wheel",
                expect = { dwell = L.ZOOM_DWELL_S },
                do_it = function(ctx)
                    local cur = L._cur
                    if cur and cur.ctx == ctx then
                        cur.elapsed = L.ZOOM_DWELL_S
                    end
                end,
            },
            {
                id = "move_piece",
                title = "Pick up a piece",
                caption = "Drag your die onto the marked spot.\nPieces move by dragging them with the left button.",
                say = "Pieces move by dragging them with the left mouse button. Drag your die onto the marked spot.",
                ff = false,
                point = { kind = "die", seat = L.SEAT },
                drag = function(ctx)
                    return { piece = H.die_guid(L.SEAT), to = H.die_spot(ctx) }
                end,
                allow = { { kind = "pickup", test = die_is } },
                expect = {
                    event = "object_dropped",
                    match = function(data, ctx)
                        return data.guid == H.die_guid(L.SEAT) and H.dist(H.die_xz(), H.die_spot(ctx)) <= 2
                    end,
                },
                do_it = function(ctx)
                    local die = H.die(L.SEAT)
                    local spot = H.die_spot(ctx)
                    if die and spot then
                        H.drop_at(die, spot[1], spot[2], 1.5)
                    end
                end,
            },
            {
                id = "read_card",
                title = "Read a card",
                caption = "Rest the pointer on your seeker card: your leader.\n"
                    .. "Hold Alt to see it large. Press Next when you have read it.",
                say = "Rest the pointer on your seeker card. That is your leader. Hold Alt to see the card large, "
                    .. "and press Next when you have read it.",
                ff = false,
                confirm = "free",
                input = "key:Alt",
                point = function()
                    local g = H.seeker_card_guid()
                    return g and { kind = "object", guid = g } or nil
                end,
                expect = {
                    check = function()
                        local hv = L._hover
                        local g = H.seeker_card_guid()
                        return hv ~= nil and g ~= nil and hv.guid == g and (L._clock - hv.t) >= L.READ_DWELL_S
                    end,
                },
                do_it = function()
                    L._hover = { guid = H.seeker_card_guid(), t = (L._clock or 0) - L.READ_DWELL_S }
                end,
            },
            {
                id = "roll",
                title = "Roll the die",
                caption = "Point at your die and press R to roll it.",
                say = "Point at your die and press R to roll it.",
                done_caption = "The lesson turned your die to 20. In a lesson every roll\n"
                    .. "is set, so the game plays out the same each time.",
                done_say = "The lesson turned your die to twenty. In a lesson every roll is set, "
                    .. "so the game plays out the same each time.",
                ff = false,
                confirm = "after",
                input = "key:R",
                die = L.PRACTICE_ROLL,
                point = { kind = "die", seat = L.SEAT },
                allow = {
                    { kind = "roll", test = die_is },
                    { kind = "pickup", test = die_is },
                },
                on_enter = function()
                    if Combat and Combat.await_player_roll then
                        pcall(Combat.await_player_roll, L.SEAT, function(value)
                            L._ptr("pop", H.die_guid(L.SEAT), tostring(value), { r = 1, g = 0.85, b = 0.3 })
                        end)
                        L._practice_waiter = Combat._roll_waiters and Combat._roll_waiters[L.SEAT]
                    end
                end,
                on_exit = function()
                    if L._practice_waiter and Combat and Combat._roll_waiters then
                        if Combat._roll_waiters[L.SEAT] == L._practice_waiter then
                            Combat._roll_waiters[L.SEAT] = nil
                        end
                    end
                    L._practice_waiter = nil
                end,
                expect = {
                    event = "die_read",
                    match = function(data)
                        return data.owner == L.SEAT
                    end,
                },
                do_it = function(ctx)
                    L.roll(L.SEAT, L.PRACTICE_ROLL, ctx.paced)
                end,
            },
            {
                id = "press_button",
                title = "Press a button",
                caption = "Questions appear at the top right, with buttons.\nPress Start the Game.",
                say = "Questions appear at the top right, with buttons. Press Start the Game.",
                point = { kind = "hud", id = "enginePromptBtn1" },
                allow = {
                    {
                        kind = "hud",
                        test = function(detail)
                            return detail.button == "btn1" and detail.type == "setup_ready"
                        end,
                    },
                },
                expect = { decision = "setup_ready" },
                when = function()
                    return H.pending("setup_ready") ~= nil
                end,
                do_it = function()
                    L.call("onDecisionBtn1")
                end,
            },
        },
    })
end
