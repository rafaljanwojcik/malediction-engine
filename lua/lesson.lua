-- Lesson: the scripted tutorial runner (S244, owner's request 2026-12-14).
--
-- The old Tutorial (lua/tutorial.lua) is a text coach beside a free game. A
-- Lesson is the opposite: a prepared board, a fixed hand, forced dice and a
-- scripted opponent, and the player does ONE physical thing per step, shown by
-- a pointer (lua/pointer.lua). A wrong click is refused and the pointer pulses.
-- The owner's rule: the tutorial must be understandable without the
-- narration; the caption is two short lines and the voice is optional.
--
-- DATA. Chapters are defined by lua/lessons/*.lua through Lesson.define_chapter:
--   { index = n, title = "...", written = bool, steps = { step, ... } }
-- `written = false` marks a chapter whose steps are plain drivers (they only
-- run during a fast-forward); a written chapter is taught. A step:
--   id       unique in its chapter
--   title    the caption's title (short)
--   caption  <= 2 short lines, ASCII, no XML characters
--   voice    optional clip key (Lesson.AUDIO_BASE .. key .. ".mp3")
--   point    what to point at, resolved to Pointer calls (see Lesson.POINT_KINDS);
--            a table or a function(ctx) returning one
--   drag     { piece = guid|fn, to = {x,z}|fn, radius = n } : Pointer.drag
--   expect   what completes the step (see Lesson._satisfied):
--              decision = type, seat = pk, value = fn(choice, ctx, data)
--              event = name, match = fn(data, ctx)
--              check = fn(ctx)            a state predicate
--              dwell = seconds            time on the step (unobservable acts)
--              any = { expect, ... }      alternatives
--   allow    { { kind = k, test = fn(detail, ctx) }, ... } : the input the
--            player may give meanwhile (Lesson.permits)
--   do_it    fn(ctx): performs the step the way the player would, through the
--            same global handlers the buttons and drops reach. Skip runs it,
--            the fast-forward runs it, the self-playing test runs it.
--   when     fn(ctx): (drivers) do_it runs once this holds
--   skip_if  fn(ctx): the step is already done / not needed: advance
--   watch    { beat, ... } a showcase by the scripted opponent (Lesson._next_beat)
--   camera   { position, pitch, yaw, distance } or fn(ctx) : Player.lookAt
--   die      the forced d20 result for the human seat's roll in this step
--   lock     true: every unit standee except `movable(ctx)` is made non-interactable
--   ff       false: skipped by the fast-forward (teaching-only steps)
--   claims   decision types the step answers itself (never answered as incidental)
--
-- EVENTS. Engine hooks call Lesson.notify(event, data) (all guarded by
-- `Lesson.on`): "decision_set" (main.lua's pending-decision hook),
-- "decision_resolved" (State.resolve_decision), "die_read" (the physical roll,
-- Combat._on_die_settled), "object_dropped" / "object_picked" (main.lua),
-- "hover" (onObjectHover below). A slow safety poll (POLL_S) re-checks state
-- predicates and is the only clock for the dwell steps.
--
-- 🔴 One top-level local budget is shared by the whole concatenated build
-- (ui.lua's C#7 note): the module body is one do-block and spends none.

Lesson = Lesson or {}

do
    Lesson.on = false
    Lesson.SEAT = "player1"
    Lesson.OPP = "player2"
    Lesson.SEEKERS = { red = "sigrith", blue = "auric" }
    Lesson.BOT_LEVEL = "easy"

    ---Seconds between two actions of the scripted opponent in a watched beat.
    Lesson.PACE_S = 1.2
    ---Seconds between two driver steps of a fast-forward.
    Lesson.FF_STEP_S = 0.15
    ---The safety poll while teaching, and while fast-forwarding.
    Lesson.POLL_S = 0.5
    Lesson.FF_POLL_S = 0.25
    ---A driver step that is not done after this long stops the fast-forward.
    Lesson.FF_STEP_TIMEOUT_S = 30
    ---A watched beat that waits longer than this moves on (teaching only).
    Lesson.BEAT_TIMEOUT_S = 20
    ---Seconds before the seeker buttons are pressed (as Tutorial.start).
    Lesson.PICK_DELAY_S = 1.0
    ---Seconds the boot waits for Start the Game (the decks are being unpacked).
    Lesson.BOOT_TIMEOUT_S = 180
    ---One refusal line per this many seconds.
    Lesson.REFUSE_LINE_GAP_S = 2

    ---Where the clips are hosted; empty = no voice. A step's `voice` key plays
    ---AUDIO_BASE .. key .. ".mp3".
    Lesson.AUDIO_BASE = ""
    Lesson.voice = true
    Lesson.list_open = true

    Lesson.CHAPTER_TITLES = {
        [0] = "The table",
        [1] = "Setup",
        [2] = "Deploy",
        [3] = "Your activation",
        [4] = "Charge and position",
        [5] = "Cards",
        [6] = "End of round",
        [7] = "Your first game",
    }
    Lesson.LAST_CHAPTER = 7

    ---@type table<integer, table>
    Lesson.CHAPTERS = Lesson.CHAPTERS or {}

    ---Every `point` kind the runner can resolve.
    Lesson.POINT_KINDS = { unit = true, hud = true, object = true, die = true, hand_card = true, point = true }

    ---Input kinds that are never refused (the lesson's own controls).
    Lesson.ALWAYS = { lesson_ui = true }

    ---Input kinds refused silently (TTS fires them for engine animations too).
    Lesson.SILENT = { zone_enter = true }

    ---Decision types the runner answers by script when no step claims them:
    ---an answer word "btn1" / "btn2" (the HUD button a player would press), or
    ---"roll" (the seat's d20, value from Lesson.die_for), or a function(d)
    ---returning one of those or nil (not answered).
    Lesson.INCIDENTAL = {
        mulligan = "btn1", -- keep
        end_phase_claim_order = "btn1",
        initiative_bid_challenger = "btn1", -- pass
        deploy_equip_select = "btn1", -- done
        concurrent_trigger_side = "btn1",
        concurrent_trigger_order = "btn1",
        retaliation_offer = "btn1", -- retaliate
        swift_reaction = "btn2", -- pass
        proactive_swift_window = "btn2", -- pass
        die_roll = "roll",
        setup_bid_tiebreak_roll = "roll",
        -- The initiative holder (the opponent, see drive_setup) goes first.
        deploy_order = function(d)
            return (d.player_key == Lesson.OPP) and "btn1" or "btn2"
        end,
        action_first_activator = function(d)
            return (d.player_key == Lesson.OPP) and "btn1" or "btn2"
        end,
        -- The setup bid's winner (the opponent, see drive_setup) takes the
        -- initiative; the other seat then picks its corner.
        setup_bid_choice = function(d)
            return (d.player_key == Lesson.OPP) and "btn2" or "btn1"
        end,
        deployment_zone_choice = function(d)
            return function()
                local pk = d.player_key
                local zone = Lesson.ZONES[pk] or 1
                local p = State.players and State.players[pk]
                local colour = (p and p.color) or ((pk == "player1") and "Red" or "Blue")
                local fn = rawget(_G, "onChooseDeploymentZone_" .. zone)
                if fn then
                    fn(nil, colour)
                end
            end
        end,
        -- From round 2 nobody buys anything in the slice.
        deploy_select = function(_d)
            if (State.round or 1) >= 2 then
                return "btn1"
            end
            return nil
        end,
    }

    ---The corners: the human low-left, the opponent across the diagonal.
    Lesson.ZONES = { player1 = 4, player2 = 1 }

    ---The forced d20 results of the incidental rolls: [type or label][seat].
    ---TERRAIN ORDER: Red places first. A setup-bid tie: Blue wins it.
    Lesson.DICE = {
        ["TERRAIN ORDER"] = { player1 = 20, player2 = 1 },
        setup_bid_tiebreak_roll = { player1 = 1, player2 = 20 },
        die_roll = { player1 = 10, player2 = 10 },
    }

    -- =====================================================================
    -- Session state (never saved except the chapter index, see save_fields)
    -- =====================================================================

    ---Reset the per-run state.
    function Lesson._reset_run()
        Lesson.mode = nil -- "boot" | "ff" | "teach" | "end" | "failed"
        Lesson.chapter = nil
        Lesson.target = nil
        Lesson.step_i = 0
        Lesson._cur = nil
        Lesson._done = {}
        Lesson._driving = 0
        Lesson._forced = {}
        Lesson._refused_pick = {}
        Lesson._last_refusal_t = nil
        Lesson._clock = 0
        Lesson._hover = nil
        Lesson._ptr_travel = 0
        Lesson._ptr_last = nil
    end
    Lesson._reset_run()
    Lesson._run = Lesson._run or 0
    Lesson._locked = Lesson._locked or {}
    Lesson._offer = nil

    -- =====================================================================
    -- Chapters
    -- =====================================================================

    ---Register a chapter (called by lua/lessons/*.lua at load).
    ---@param ch table
    ---@return table ch
    function Lesson.define_chapter(ch)
        assert(type(ch) == "table" and type(ch.index) == "number", "a chapter needs an index")
        assert(type(ch.steps) == "table", "a chapter needs steps")
        ch.title = ch.title or Lesson.CHAPTER_TITLES[ch.index]
        Lesson.CHAPTERS[ch.index] = ch
        return ch
    end

    ---@param i integer
    ---@return table|nil
    function Lesson.chapter_obj(i)
        return Lesson.CHAPTERS[i]
    end

    ---The first written chapter at or after `i`, or nil.
    ---@param i integer
    ---@return integer|nil
    function Lesson.next_written(i)
        for k = i, Lesson.LAST_CHAPTER do
            local ch = Lesson.CHAPTERS[k]
            if ch and ch.written then
                return k
            end
        end
        return nil
    end

    -- =====================================================================
    -- Small helpers
    -- =====================================================================

    ---A value or the result of calling it with ctx.
    function Lesson._v(x, ctx)
        if type(x) == "function" then
            return x(ctx)
        end
        return x
    end

    ---One guarded XmlUI attribute write.
    function Lesson._set(id, attr, value)
        local ui = rawget(_G, "UI")
        if ui == nil or ui.setAttribute == nil then
            return
        end
        pcall(ui.setAttribute, id, attr, value)
    end

    ---Call a Pointer function when the module is loaded. Never throws.
    function Lesson._ptr(name, ...)
        local p = rawget(_G, "Pointer")
        if p == nil or type(p[name]) ~= "function" then
            return nil
        end
        local ok, r = pcall(p[name], ...)
        return ok and r or nil
    end

    function Lesson._say(msg, rgb)
        if printToAll then
            pcall(printToAll, msg, rgb or { r = 0.6, g = 0.85, b = 1 })
        end
    end

    ---Run `fn(...)` as the lesson itself (an input the guard lets through).
    ---@return boolean ok
    function Lesson._drive(fn, ...)
        if type(fn) ~= "function" then
            return false
        end
        Lesson._driving = (Lesson._driving or 0) + 1
        local ok, err = pcall(fn, ...)
        Lesson._driving = Lesson._driving - 1
        if not ok then
            Lesson._say("[Lesson] a scripted step failed: " .. tostring(err), { r = 1, g = 0.5, b = 0.4 })
        end
        return ok
    end

    ---Call global `name` as the lesson (a button / drop handler).
    function Lesson.call(name, ...)
        return Lesson._drive(rawget(_G, name), ...)
    end

    ---After `secs` (this run only, while on).
    function Lesson._after(secs, fn)
        local run = Lesson._run
        local function go()
            if Lesson.on and Lesson._run == run then
                fn()
            end
        end
        local wait = rawget(_G, "Wait")
        if wait ~= nil and wait.time ~= nil then
            wait.time(go, secs)
        else
            go()
        end
    end

    ---Run `fn` once `pred()` holds, checking every 0.2 s; `on_timeout` (or `fn`)
    ---after `timeout` seconds.
    function Lesson._await(pred, fn, timeout, on_timeout)
        local waited = 0
        local function poll()
            local ok, yes = pcall(pred)
            if ok and yes then
                fn()
                return
            end
            if timeout and waited >= timeout then
                local last = on_timeout or fn
                last()
                return
            end
            waited = waited + 0.2
            Lesson._after(0.2, poll)
        end
        poll()
    end

    ---The colour the human plays (Red: Bot.setup_vs_bot seats the human there).
    ---@return string
    function Lesson.human_color()
        local p = State.players and State.players[Lesson.SEAT]
        return (p and p.color) or "Red"
    end

    ---The human's Player, or nil. `Player` is userdata in TTS: no type() test.
    function Lesson.human_player()
        local ok, pl = pcall(function()
            return Player[Lesson.human_color()]
        end)
        if ok and pl ~= nil then
            return pl
        end
        return nil
    end

    -- =====================================================================
    -- Game readers the chapter files share (Lesson.H)
    -- =====================================================================

    Lesson.H = Lesson.H or {}

    ---The unit id of `pk`'s seeker on the board, or nil.
    function Lesson.H.seeker_uid(pk)
        local name = State.players and State.players[pk] and State.players[pk].seeker_card
        local best = nil
        for uid, u in pairs(State.units or {}) do
            if u.owner == pk and (name == nil or u.card_name == name) then
                if best == nil or tostring(uid) < tostring(best) then
                    best = uid
                end
            end
        end
        return best
    end

    ---A unit's standee GUID, or nil.
    function Lesson.H.guid(uid)
        local u = uid and State.units and State.units[uid]
        return u and u.guid or nil
    end

    ---A unit's standee object, or nil.
    function Lesson.H.obj(uid)
        local g = Lesson.H.guid(uid)
        if g and getObjectFromGUID then
            local ok, o = pcall(getObjectFromGUID, g)
            if ok then
                return o
            end
        end
        return nil
    end

    ---{x, z} of a unit.
    function Lesson.H.xz(uid)
        local u = uid and State.units and State.units[uid]
        local p = u and u.position
        if not p then
            return nil
        end
        return { p.x or p[1], p.z or p[3] }
    end

    ---A unit's base radius in inches.
    function Lesson.H.radius(uid)
        if Movement and Movement.base_radius_of then
            local ok, r = pcall(Movement.base_radius_of, uid, 1.15)
            if ok and type(r) == "number" then
                return r
            end
        end
        return 1.15
    end

    ---The point `dist` inches from `from_uid` toward `to_uid` (x, z).
    function Lesson.H.toward(from_uid, to_uid, dist)
        local a, b = Lesson.H.xz(from_uid), Lesson.H.xz(to_uid)
        if not (a and b) then
            return nil
        end
        local dx, dz = b[1] - a[1], b[2] - a[2]
        local len = math.sqrt(dx * dx + dz * dz)
        if len < 1e-6 then
            return { a[1], a[2] }
        end
        return { a[1] + dx / len * dist, a[2] + dz / len * dist }
    end

    ---The point on the line target -> mover, `gap` inches rim to rim from the
    ---target (where a mover ends in base contact, short of overlapping).
    function Lesson.H.contact_spot(mover_uid, target_uid, gap)
        local t, m = Lesson.H.xz(target_uid), Lesson.H.xz(mover_uid)
        if not (t and m) then
            return nil
        end
        local dx, dz = m[1] - t[1], m[2] - t[2]
        local len = math.sqrt(dx * dx + dz * dz)
        if len < 1e-6 then
            return nil
        end
        local off = Lesson.H.radius(mover_uid) + Lesson.H.radius(target_uid) + (gap or 0.2)
        return { t[1] + dx / len * off, t[2] + dz / len * off }
    end

    ---Rim-to-rim distance between two units (inches).
    function Lesson.H.rim_gap(a_uid, b_uid)
        local a, b = Lesson.H.xz(a_uid), Lesson.H.xz(b_uid)
        if not (a and b) then
            return math.huge
        end
        return Lesson.H.dist(a, b) - Lesson.H.radius(a_uid) - Lesson.H.radius(b_uid)
    end

    ---Are two units in melee reach of each other (the engine's own measure)?
    function Lesson.H.in_reach(a_uid, b_uid)
        local range = (Config and Config.MELEE_RANGE) or 1
        if Movement and Movement.is_within then
            local ok, yes = pcall(Movement.is_within, a_uid, b_uid, range)
            if ok then
                return yes == true
            end
        end
        return Lesson.H.rim_gap(a_uid, b_uid) <= range + 1e-6
    end

    ---The camera yaw that looks across the table from the human's seat (its
    ---hand faces the table). nil when unreadable.
    function Lesson.H.seat_yaw()
        local pl = Lesson.human_player()
        if pl == nil then
            return nil
        end
        local ok, t = pcall(function()
            return pl.getHandTransform()
        end)
        if not ok or t == nil then
            return nil
        end
        local y = nil
        pcall(function()
            local r = t.rotation
            y = r and (r.y or r[2])
        end)
        if type(y) ~= "number" then
            return nil
        end
        -- Measured live 2026-12-14: Red's hand is at z = -28 with rotation.y 0 and
        -- Red's natural view is camera yaw 0 (yaw 180 looks from Blue's side).
        return y % 360
    end

    ---A camera framing the table from the human's side.
    function Lesson.H.overview(distance, pitch)
        local yaw = Lesson.H.seat_yaw() or 0
        return { position = { 0, 1, 0 }, pitch = pitch or 65, yaw = yaw, distance = distance or 40 }
    end

    ---Distance in inches between two points {x,z}.
    function Lesson.H.dist(a, b)
        if not (a and b) then
            return math.huge
        end
        local dx, dz = a[1] - b[1], a[2] - b[2]
        return math.sqrt(dx * dx + dz * dz)
    end

    ---The pending decision when it is of `dtype` for `pk` (any seat when nil).
    function Lesson.H.pending(dtype, pk)
        local d = State.pending_decision
        if d and d.type == dtype and (pk == nil or d.player_key == pk or (d.context and d.context.roll_for == pk)) then
            return d
        end
        return nil
    end

    ---No standee is gliding or flying (Bridge's own motion record).
    function Lesson.H.calm()
        if Bridge and Bridge.any_standee_in_motion then
            local ok, moving = pcall(Bridge.any_standee_in_motion)
            return not (ok and moving)
        end
        return true
    end

    ---Is an object at rest (or unreadable)?
    function Lesson.H.resting(obj)
        if obj == nil then
            return true
        end
        local ok, r = pcall(function()
            return obj.resting
        end)
        return not ok or r ~= false
    end

    ---Put `obj` at (x, y, z) the way a hand would leave it (level, upright for
    ---the seat), then call the drop handler as TTS does on a release.
    ---`smooth` (a watched beat): glide first, drop once it rests.
    function Lesson.H.drop_at(obj, x, z, y, yaw, smooth, after)
        if obj == nil then
            return false
        end
        local pos = { x, y or 1.1, z }
        local function release()
            Lesson.call("onObjectDrop", nil, obj)
            if after then
                after()
            end
        end
        if smooth then
            pcall(function()
                obj.setPositionSmooth(pos, false, false)
            end)
            Lesson._await(function()
                local ok, moving = pcall(function()
                    return obj.isSmoothMoving()
                end)
                return not (ok and moving)
            end, release, 5)
            return true
        end
        pcall(function()
            obj.setPosition(pos)
            if yaw then
                obj.setRotation({ 0, yaw, 0 })
            end
        end)
        release()
        return true
    end

    ---The physical die of a seat, or nil.
    function Lesson.H.die(pk)
        if Bridge and Bridge.get_player_die then
            local ok, d = pcall(Bridge.get_player_die, pk)
            if ok then
                return d
            end
        end
        return nil
    end

    function Lesson.H.die_guid(pk)
        local d = Lesson.H.die(pk)
        if d == nil then
            return nil
        end
        local ok, g = pcall(function()
            return d.getGUID()
        end)
        return ok and g or nil
    end

    -- =====================================================================
    -- Dice
    -- =====================================================================

    ---The forced value for an incidental roll of decision `d` by `pk`.
    function Lesson.die_for(d, pk)
        local ctx = d and d.context or {}
        local row = (ctx.label and Lesson.DICE[ctx.label]) or Lesson.DICE[d and d.type or "die_roll"]
        local cur = Lesson._cur
        if cur and cur.step.opp_die and pk == Lesson.OPP then
            return Lesson._v(cur.step.opp_die, cur.ctx)
        end
        return (row and row[pk]) or 10
    end

    ---Roll seat `pk`'s d20 for value `value`. Paced (a watched beat): the
    ---physical die is tossed and its settle goes through the same path a
    ---player's roll takes (onObjectRandomize -> Combat._on_die_settled), with
    ---the face forced (Lesson.die_result). Instant: the seat's roll waiter --
    ---the callback the physical roll reaches -- is called with the value.
    function Lesson.roll(pk, value, paced)
        Lesson._forced[pk] = value
        local die = paced and Lesson.H.die(pk) or nil
        if die ~= nil then
            local tossed = pcall(function()
                local p = die.getPosition()
                die.setPosition({ p.x or p[1], (p.y or p[2]) + 2, p.z or p[3] })
                die.randomize()
            end)
            if tossed then
                Lesson.call("onObjectRandomize", die, nil)
                return true
            end
        end
        local w = Combat and Combat._roll_waiters and Combat._roll_waiters[pk]
        if w then
            local ok = Lesson._drive(w, value)
            Lesson.notify("die_read", { owner = pk, value = value })
            return ok
        end
        return false
    end

    ---Combat._on_die_settled's hook: the value a settled die of `owner` reads
    ---while a lesson runs. A forced value turns the die to that face.
    ---@return number
    function Lesson.die_result(owner, raw, die_obj)
        if not Lesson.on then
            return raw
        end
        local v = Lesson._forced and Lesson._forced[owner]
        if v ~= nil then
            pcall(function()
                die_obj.setValue(v)
            end)
        else
            v = raw
        end
        Lesson.notify("die_read", { owner = owner, value = v })
        return v
    end

    -- =====================================================================
    -- The input guard
    -- =====================================================================

    ---May the human give this input now? Outside a lesson: always.
    ---@param kind string
    ---@param detail table|nil
    ---@return boolean
    function Lesson.permits(kind, detail)
        if not Lesson.on then
            return true
        end
        if (Lesson._driving or 0) > 0 or Lesson.ALWAYS[kind] then
            return true
        end
        local cur = Lesson._cur
        if Lesson.mode ~= "teach" or cur == nil then
            return false
        end
        if cur.step.watch and not cur.watch_done then
            return false
        end
        for _, a in ipairs(cur.step.allow or {}) do
            if a.kind == kind then
                if a.test == nil then
                    return true
                end
                local ok, yes = pcall(a.test, detail or {}, cur.ctx)
                if ok and yes then
                    return true
                end
            end
        end
        return false
    end

    ---The choke points' one call: true when the input is refused (the caller
    ---then returns, changing nothing). A refused input pulses the pointer and
    ---shows one short line.
    ---@return boolean refused
    function Lesson.refuse(kind, detail)
        if Lesson.permits(kind, detail) then
            return false
        end
        if Lesson.mode == "teach" and not Lesson.SILENT[kind] then
            Lesson._ptr("pulse")
            local t = Lesson._clock or 0
            if Lesson._last_refusal_t == nil or t - Lesson._last_refusal_t >= Lesson.REFUSE_LINE_GAP_S then
                Lesson._last_refusal_t = t
                local cur = Lesson._cur
                local what = cur and cur.step.title or "the highlighted step"
                if cur and cur.step.watch and not cur.watch_done then
                    what = "watch the opponent"
                end
                Lesson._say("Follow the arrow: " .. what .. ".", { r = 1, g = 0.8, b = 0.4 })
            end
        end
        return true
    end

    ---onObjectPickUp's call: refuse, and remember the piece so its drop puts it back.
    function Lesson.refuse_pickup(guid)
        if Lesson.refuse("pickup", { guid = guid }) then
            Lesson._refused_pick[guid] = true
            return true
        end
        Lesson.notify("object_picked", { guid = guid })
        return false
    end

    ---onObjectDrop's call: true when the drop must be undone (the caller puts
    ---the piece back where it was picked up and returns). The pickup decides:
    ---a piece the guard let the player lift may be dropped (the step's own
    ---check then judges where), a refused one goes back.
    function Lesson.refuse_drop(guid)
        if guid and Lesson._refused_pick[guid] then
            Lesson._refused_pick[guid] = nil
            return true
        end
        return false
    end

    ---Make every unit standee but the movable ones non-interactable (a first
    ---line; the guard is the real one). Restored at the step's end.
    function Lesson._lock_pieces(movable)
        local keep = {}
        for _, uid in ipairs(movable or {}) do
            local g = Lesson.H.guid(uid)
            if g then
                keep[g] = true
            end
        end
        for _, u in pairs(State.units or {}) do
            if u.guid and not keep[u.guid] and Lesson._locked[u.guid] == nil then
                local o = getObjectFromGUID and getObjectFromGUID(u.guid)
                if o then
                    local ok, was = pcall(function()
                        return o.interactable
                    end)
                    if ok then
                        Lesson._locked[u.guid] = (was ~= false)
                        pcall(function()
                            o.interactable = false
                        end)
                    end
                end
            end
        end
    end

    function Lesson._unlock_pieces()
        for guid, was in pairs(Lesson._locked) do
            local o = getObjectFromGUID and getObjectFromGUID(guid)
            if o then
                pcall(function()
                    o.interactable = was
                end)
            end
        end
        Lesson._locked = {}
    end

    -- =====================================================================
    -- The scripted opponent and the incidental prompts
    -- =====================================================================

    ---Does the current step (or its watch beat) answer `d` itself?
    function Lesson._claims(cur, d)
        if cur == nil or d == nil then
            return false
        end
        local step = cur.step
        local e = step.expect or {}
        if e.decision == d.type and (e.seat == nil or e.seat == d.player_key) then
            return true
        end
        for _, t in ipairs(step.claims or {}) do
            if t == d.type then
                return true
            end
        end
        local b = cur.beat and step.watch and step.watch[cur.beat]
        for _, t in ipairs((b and b.claims) or {}) do
            if t == d.type then
                return true
            end
        end
        if Lesson.mode == "ff" and step.when and not cur.did then
            local ok, yes = pcall(step.when, cur.ctx)
            if ok and yes then
                return true
            end
        end
        return false
    end

    ---The incidental answer word for `d`, or nil.
    function Lesson._incidental(d)
        local a = Lesson.INCIDENTAL[d.type]
        if type(a) == "function" then
            local ok, r = pcall(a, d)
            a = ok and r or nil
        end
        return a
    end

    ---Answer `d` with an answer word, as the player at that seat would.
    function Lesson.answer(d, word, paced)
        if State.pending_decision ~= d then
            return false
        end
        if word == "btn1" then
            return Lesson.call("onDecisionBtn1")
        elseif word == "btn2" then
            return Lesson.call("onDecisionBtn2")
        elseif word == "roll" then
            local pk = (d.context and d.context.roll_for) or d.player_key
            return Lesson.roll(pk, Lesson.die_for(d, pk), paced)
        elseif type(word) == "function" then
            return Lesson._drive(word, d)
        end
        return false
    end

    ---A decision was raised: point again, and answer it when it is an
    ---incidental prompt no step claims (the opponent's always; the human's only
    ---the types in INCIDENTAL, which never teach anything in this slice).
    function Lesson._on_decision_set(d)
        if type(d) ~= "table" or (Lesson.mode ~= "teach" and Lesson.mode ~= "ff") then
            return
        end
        if Lesson._claims(Lesson._cur, d) then
            return
        end
        local word = Lesson._incidental(d)
        if not word then
            return
        end
        local paced = Lesson.mode == "teach"
        Lesson._after(paced and Lesson.PACE_S or Lesson.FF_STEP_S, function()
            if State.pending_decision == d and not Lesson._claims(Lesson._cur, d) then
                Lesson.answer(d, word, paced)
            end
        end)
    end

    ---Bot.tick's hold: the free bot does not play while a lesson runs, nor
    ---while the "continue the lesson?" offer is up after a reload.
    ---@return boolean
    function Lesson.bot_must_wait()
        return Lesson.on == true or Lesson._offer ~= nil
    end

    -- =====================================================================
    -- Events
    -- =====================================================================

    ---Does (event, data) meet expect `e`?
    function Lesson._event_matches(e, event, data, ctx)
        if type(e) ~= "table" then
            return false
        end
        if e.decision then
            if event ~= "decision_resolved" or type(data) ~= "table" or data.type ~= e.decision then
                return false
            end
            if e.seat and data.player_key ~= e.seat then
                return false
            end
            if e.value then
                local ok, yes = pcall(e.value, data.choice, ctx, data)
                return ok and yes and true or false
            end
            return true
        end
        if e.event then
            if event ~= e.event then
                return false
            end
            if e.match then
                local ok, yes = pcall(e.match, data, ctx)
                return ok and yes and true or false
            end
            return true
        end
        return false
    end

    ---The engine hooks' one call. Inert when no lesson runs.
    ---@param event string
    ---@param data any
    function Lesson.notify(event, data)
        if not Lesson.on then
            return
        end
        local cur = Lesson._cur
        if cur then
            local e = cur.step.expect
            if Lesson._event_matches(e, event, data, cur.ctx) then
                cur.matched = true
            end
            for i, alt in ipairs((e and e.any) or {}) do
                if Lesson._event_matches(alt, event, data, cur.ctx) then
                    cur.matched_any = cur.matched_any or {}
                    cur.matched_any[i] = true
                end
            end
            if cur.step.on_event then
                pcall(cur.step.on_event, cur.ctx, event, data)
            end
        end
        if event == "hover" and type(data) == "table" then
            Lesson._hover = { guid = data.guid, t = Lesson._clock or 0 }
        end
        if event == "decision_set" then
            Lesson._on_decision_set(data)
        end
        if event == "decision_set" or event == "repaint" then
            Lesson._repoint()
        end
        Lesson._check()
    end

    -- =====================================================================
    -- Steps
    -- =====================================================================

    ---Is one expect met?
    function Lesson._one_met(e, cur, matched)
        if type(e) ~= "table" then
            return false
        end
        local needs_event = (e.decision ~= nil) or (e.event ~= nil)
        if needs_event and not matched then
            return false
        end
        if e.check then
            local ok, yes = pcall(e.check, cur.ctx)
            if not (ok and yes) then
                return false
            end
        end
        if e.dwell and (cur.elapsed or 0) < e.dwell then
            return false
        end
        return needs_event or e.check ~= nil or e.dwell ~= nil
    end

    ---Is the current step done?
    function Lesson._satisfied(cur)
        local step = cur.step
        if step.watch and not cur.watch_done then
            return false
        end
        local e = step.expect
        if e == nil then
            return step.watch ~= nil
        end
        if Lesson._one_met(e, cur, cur.matched) then
            return true
        end
        for i, alt in ipairs(e.any or {}) do
            if Lesson._one_met(alt, cur, cur.matched_any and cur.matched_any[i]) then
                return true
            end
        end
        return false
    end

    ---Advance when the current step is done.
    function Lesson._check()
        local cur = Lesson._cur
        if not Lesson.on or cur == nil or cur.leaving then
            return
        end
        if Lesson._satisfied(cur) then
            Lesson._leave(cur)
        end
    end

    ---The context handed to a step's functions.
    function Lesson._ctx(ch, step)
        return {
            lesson = Lesson,
            chapter = ch,
            step = step,
            seat = Lesson.SEAT,
            opp = Lesson.OPP,
            mode = Lesson.mode,
            paced = Lesson.mode == "teach",
            H = Lesson.H,
        }
    end

    ---Leave the current step and enter the next (deferred: never re-entrant).
    function Lesson._leave(cur)
        cur.leaving = true
        Lesson._done[cur.ch.index] = Lesson._done[cur.ch.index] or {}
        Lesson._done[cur.ch.index][cur.step.id] = true
        if cur.step.on_exit then
            pcall(cur.step.on_exit, cur.ctx)
        end
        Lesson._forced = {}
        Lesson._unlock_pieces()
        Lesson._ptr("clear")
        Lesson._cur = nil
        -- At once: a decision raised by the answer that ended this step must
        -- meet the NEXT step (which may claim it), not this one.
        Lesson.step_i = Lesson.step_i + 1
        Lesson._enter()
    end

    ---Enter step `step_i` of the current chapter.
    function Lesson._enter()
        local ch = Lesson.CHAPTERS[Lesson.chapter]
        local step = ch and ch.steps[Lesson.step_i]
        if step == nil then
            Lesson._chapter_done()
            return
        end
        local cur = { ch = ch, step = step, elapsed = 0, did = false }
        cur.ctx = Lesson._ctx(ch, step)
        Lesson._cur = cur
        if Lesson.mode == "ff" and step.ff == false then
            Lesson._leave(cur)
            return
        end
        if step.skip_if then
            local ok, yes = pcall(step.skip_if, cur.ctx)
            if ok and yes then
                Lesson._leave(cur)
                return
            end
        end
        if step.die ~= nil then
            Lesson._forced[Lesson.SEAT] = Lesson._v(step.die, cur.ctx)
        end
        if step.on_enter then
            pcall(step.on_enter, cur.ctx)
        end
        if Lesson.mode == "teach" then
            Lesson.paint()
            if step.camera ~= nil then
                Lesson._camera(step.camera, cur.ctx)
            else
                Lesson._auto_camera(cur)
            end
            if step.lock then
                Lesson._lock_pieces(step.movable and Lesson._v(step.movable, cur.ctx) or {})
            end
            Lesson._repoint()
            Lesson._play_voice(step.voice)
        end
        if step.watch then
            cur.beat = 0
            Lesson._next_beat(cur)
        end
        -- A pending decision raised before this step began is the step's own
        -- question (or an incidental one): look at it now, as if just raised.
        if State.pending_decision then
            Lesson._on_decision_set(State.pending_decision)
        end
        Lesson._check()
    end

    ---Skip: perform the current step now, as the player would have.
    function Lesson.skip()
        local cur = Lesson._cur
        if not Lesson.on or cur == nil or Lesson.mode ~= "teach" then
            return false
        end
        if cur.step.watch then
            cur.fast = true
            return true
        end
        cur.did = true
        local ok = Lesson._drive(cur.step.do_it, cur.ctx)
        Lesson._check()
        return ok
    end

    -- =====================================================================
    -- Watched beats (the scripted opponent's showcase)
    -- =====================================================================

    ---A beat: { caption, act = fn(ctx), ready = fn(ctx), done = fn(ctx),
    ---pop = fn(ctx), pace = s, claims = { types }, camera }.
    function Lesson._next_beat(cur)
        if Lesson._cur ~= cur then
            return
        end
        cur.beat = (cur.beat or 0) + 1
        local b = cur.step.watch[cur.beat]
        if b == nil then
            cur.watch_done = true
            Lesson._check()
            return
        end
        local fast = Lesson.mode ~= "teach" or cur.fast
        cur.ctx.paced = not fast
        if not fast then
            if b.caption then
                Lesson.paint(b.caption)
            end
            Lesson._camera(b.camera, cur.ctx)
        end
        local timeout = fast and Lesson.FF_STEP_TIMEOUT_S or (b.timeout or Lesson.BEAT_TIMEOUT_S)
        local function finish()
            if b.after then
                pcall(b.after, cur.ctx)
            end
            Lesson._next_beat(cur)
        end
        local function act()
            if Lesson._cur ~= cur then
                return
            end
            if b.act then
                Lesson._drive(b.act, cur.ctx)
            end
            if b.done then
                Lesson._await(
                    function()
                        return Lesson._cur == cur and b.done(cur.ctx)
                    end,
                    finish,
                    timeout,
                    function()
                        Lesson._beat_timeout(cur, b)
                    end
                )
            else
                finish()
            end
        end
        Lesson._after(fast and Lesson.FF_STEP_S or (b.pace or Lesson.PACE_S), function()
            if b.ready then
                Lesson._await(
                    function()
                        return Lesson._cur == cur and b.ready(cur.ctx)
                    end,
                    act,
                    timeout,
                    function()
                        Lesson._beat_timeout(cur, b)
                    end
                )
            else
                act()
            end
        end)
    end

    function Lesson._beat_timeout(cur, b)
        if Lesson._cur ~= cur then
            return
        end
        if Lesson.mode == "ff" then
            Lesson._fail("watch beat '" .. tostring(b.caption or cur.beat) .. "' of " .. tostring(cur.step.id))
            return
        end
        Lesson._say("[Lesson] the opponent's move did not come; going on.", { r = 1, g = 0.7, b = 0.4 })
        Lesson._next_beat(cur)
    end

    -- =====================================================================
    -- Chapters: start, fast-forward, end
    -- =====================================================================

    ---Begin chapter `i` (mode already set).
    function Lesson._begin_chapter(i)
        local ch = Lesson.CHAPTERS[i]
        if ch == nil then
            Lesson._fail("chapter " .. tostring(i) .. " is not defined")
            return
        end
        Lesson.chapter = i
        Lesson.step_i = 1
        if ch.written and i == Lesson.target then
            Lesson.mode = "teach"
            if ch.on_start then
                pcall(ch.on_start, Lesson._ctx(ch, nil))
            end
        elseif Lesson.mode ~= "ff" then
            Lesson.mode = "ff"
        end
        Lesson.paint()
        Lesson._enter()
    end

    ---The current chapter's last step is done.
    function Lesson._chapter_done()
        local i = Lesson.chapter
        if Lesson.mode == "teach" then
            local nxt = Lesson.next_written(i + 1)
            local unwritten_gap = nxt and nxt > i + 1
            if nxt and not unwritten_gap then
                Lesson.target = nxt
                Lesson._begin_chapter(nxt)
                return
            end
            if nxt then
                -- Chapters i+1 .. nxt-1 are drivers only: play them out.
                Lesson.target = nxt
                Lesson.mode = "ff"
                Lesson._begin_chapter(i + 1)
                return
            end
            Lesson.mode = "end"
            Lesson._cur = nil
            Lesson._ptr("clear")
            Lesson.paint()
            Lesson.show_offer("end", i)
            return
        end
        -- Fast-forward: on to the next chapter; the target one is taught.
        local nxt = i + 1
        if Lesson.CHAPTERS[nxt] == nil then
            Lesson._fail("no chapter " .. tostring(nxt) .. " to go on to")
            return
        end
        Lesson._begin_chapter(nxt)
    end

    ---The fast-forward could not get the table ready: say where, and stop
    ---driving (the game stays as it is; Replay tries again).
    function Lesson._fail(where)
        Lesson.mode = "failed"
        Lesson._cur = nil
        Lesson._ptr("clear")
        Lesson._say("[Lesson] Could not prepare the table: " .. tostring(where) .. ".", { r = 1, g = 0.5, b = 0.4 })
        Lesson.paint("The table could not be prepared.\nPress Replay chapter to try again.")
    end

    ---Start a lesson at chapter `chapter` (default 0): a new Easy vs-Bot game
    ---through the normal menu chain (Bot.setup_vs_bot, the seeker buttons,
    ---their confirm), then, at Start the Game, chapter 0 taught or a
    ---fast-forward to `chapter`.
    ---@param player userdata|nil the Player who pressed the button
    ---@param chapter integer|nil
    function Lesson.start(player, chapter)
        chapter = Lesson.next_written(chapter or 0) or 0
        local colour = nil
        pcall(function()
            colour = player and player.color
        end)
        Lesson._restarting = true
        if Tutorial and Tutorial.on and Tutorial.stop then
            Tutorial.stop()
        end
        if Lesson.on then
            Lesson._teardown()
        end
        Lesson._offer = nil
        Lesson.show_offer(nil)
        if Bot and Bot.setup_vs_bot then
            pcall(Bot.setup_vs_bot, player, Lesson.BOT_LEVEL, true)
        end
        Lesson._restarting = false
        Lesson._run = (Lesson._run or 0) + 1
        Lesson._reset_run()
        Lesson.on = true
        Lesson.mode = "boot"
        Lesson.target = chapter
        Lesson.chapter = chapter
        Lesson._starter_colour = colour
        Lesson._prompts_were = nil
        Lesson.show_panels(true)
        Lesson.paint("Preparing the table...")
        Lesson._after(Lesson.PICK_DELAY_S, function()
            local red = rawget(_G, "onSeekerRed_" .. Lesson.SEEKERS.red)
            local blue = rawget(_G, "onSeekerBlue_" .. Lesson.SEEKERS.blue)
            local confirm = rawget(_G, "onConfirmSeekers")
            if red and blue and confirm then
                Lesson._drive(red)
                Lesson._drive(blue)
                Lesson._drive(confirm)
            end
        end)
        Lesson._await(
            function()
                return Lesson.H.pending("setup_ready") ~= nil
            end,
            function()
                Lesson._swift_prompts_off()
                Lesson.mode = (chapter == 0) and "teach" or "ff"
                Lesson._begin_chapter(0)
            end,
            Lesson.BOOT_TIMEOUT_S,
            function()
                Lesson._fail("the decks were not laid out")
            end
        )
        Lesson._loop(Lesson._run)
    end

    ---Replay the current chapter / jump to chapter `i` (restart + fast-forward).
    function Lesson.start_chapter(i)
        Lesson.start(Lesson.human_player(), i)
    end

    ---Reaction prompts off for the human seat while the lesson runs (a
    ---proactive swift window between the opponent's actions would be a
    ---question no step teaches). Through the HUD toggle's own engine entry
    ---point; put back at stop.
    function Lesson._swift_prompts_off()
        if
            State.swift_prompts_on
            and State.swift_prompts_on(Lesson.SEAT)
            and UI_Engine
            and UI_Engine.toggle_swift_prompts
        then
            pcall(UI_Engine.toggle_swift_prompts, Lesson.SEAT)
            Lesson._prompts_were = true
        end
    end

    ---Undo everything the lesson set (no panel change).
    function Lesson._teardown()
        Lesson._run = (Lesson._run or 0) + 1
        Lesson._forced = {}
        Lesson._unlock_pieces()
        Lesson._ptr("clear")
        if Lesson._prompts_were and State.swift_prompts_on and not State.swift_prompts_on(Lesson.SEAT) then
            if UI_Engine and UI_Engine.toggle_swift_prompts then
                pcall(UI_Engine.toggle_swift_prompts, Lesson.SEAT)
            end
        end
        Lesson._prompts_were = nil
        -- A practice waiter of chapter 0 must not answer a later roll.
        if Lesson._practice_waiter and Combat and Combat._roll_waiters then
            if Combat._roll_waiters[Lesson.SEAT] == Lesson._practice_waiter then
                Combat._roll_waiters[Lesson.SEAT] = nil
            end
        end
        Lesson._practice_waiter = nil
        Lesson.on = false
        Lesson._cur = nil
        Lesson.mode = nil
    end

    ---Leave the lesson: everything restored, the panels hidden. The game in
    ---progress goes on against the Easy bot (its hold ends).
    function Lesson.stop()
        if not Lesson.on and Lesson._offer == nil then
            return
        end
        Lesson._teardown()
        Lesson._offer = nil
        Lesson.show_panels(false)
        Lesson.show_offer(nil)
    end

    ---The poll: the clock of the dwell steps, the pointer-travel sampler of
    ---chapter 0, the fast-forward's do_it and timeout, and the safety re-check.
    function Lesson._loop(run)
        if not Lesson.on or run ~= Lesson._run then
            return
        end
        local dt = (Lesson.mode == "ff") and Lesson.FF_POLL_S or Lesson.POLL_S
        pcall(Lesson._tick, dt)
        local wait = rawget(_G, "Wait")
        if wait ~= nil and wait.time ~= nil then
            wait.time(function()
                Lesson._loop(run)
            end, dt)
        end
    end

    ---One poll tick of `dt` seconds.
    function Lesson._tick(dt)
        Lesson._clock = (Lesson._clock or 0) + dt
        local cur = Lesson._cur
        if cur == nil then
            return
        end
        cur.elapsed = (cur.elapsed or 0) + dt
        if Lesson.mode == "teach" then
            Lesson._sample_pointer()
        end
        local again = cur.step.again
        if Lesson.mode == "ff" and cur.did and again and (cur.elapsed - (cur.did_at or 0)) >= again then
            cur.did = false
        end
        if Lesson.mode == "ff" and not cur.step.watch and not cur.did then
            local ready = true
            if cur.step.when then
                local ok, yes = pcall(cur.step.when, cur.ctx)
                ready = ok and yes and true or false
            end
            if ready then
                cur.did = true
                cur.did_at = cur.elapsed
                Lesson._drive(cur.step.do_it, cur.ctx)
            end
        end
        Lesson._retry_incidental()
        if Lesson.mode == "ff" and cur.elapsed > (cur.step.timeout or Lesson.FF_STEP_TIMEOUT_S) then
            Lesson._fail("step " .. tostring(cur.step.id) .. " of chapter " .. tostring(cur.ch.index))
            return
        end
        Lesson._check()
    end

    ---An incidental prompt still up a while after it was answered (an answer
    ---the engine set aside, e.g. a click while a hand was still landing) is
    ---answered again.
    Lesson.RETRY_S = 3
    function Lesson._retry_incidental()
        local d = State.pending_decision
        if type(d) ~= "table" then
            Lesson._seen = nil
            return
        end
        local seen = Lesson._seen
        if seen == nil or seen.d ~= d then
            Lesson._seen = { d = d, t = Lesson._clock }
            return
        end
        if (Lesson._clock - seen.t) < Lesson.RETRY_S or Lesson._claims(Lesson._cur, d) then
            return
        end
        local word = Lesson._incidental(d)
        if word == "roll" and Lesson.mode == "teach" and (Lesson._clock - seen.t) < 3 * Lesson.RETRY_S then
            return -- a tossed die may still be tumbling
        end
        if word then
            seen.t = Lesson._clock
            Lesson.answer(d, word, Lesson.mode == "teach")
        end
    end

    ---Chapter 0's "look around": how far the human's pointer has travelled.
    function Lesson._sample_pointer()
        local pl = Lesson.human_player()
        if pl == nil then
            return
        end
        local ok, p = pcall(function()
            return pl.getPointerPosition()
        end)
        if not ok or type(p) ~= "table" and type(p) ~= "userdata" then
            return
        end
        local x, z = nil, nil
        pcall(function()
            x, z = p.x or p[1], p.z or p[3]
        end)
        if type(x) ~= "number" or type(z) ~= "number" then
            return
        end
        local last = Lesson._ptr_last
        if last then
            Lesson._ptr_travel = (Lesson._ptr_travel or 0) + Lesson.H.dist(last, { x, z })
        end
        Lesson._ptr_last = { x, z }
    end

    -- =====================================================================
    -- Pointing, camera, voice
    -- =====================================================================

    ---Resolve the current step's `point` and `drag` to Pointer calls. Called at
    ---step entry and on every raised decision (buttons are repainted then).
    function Lesson._repoint()
        local cur = Lesson._cur
        if cur == nil or Lesson.mode ~= "teach" or rawget(_G, "Pointer") == nil then
            return
        end
        local step = cur.step
        if step.watch and not cur.watch_done then
            return
        end
        Lesson._ptr("clear", "point")
        Lesson._ptr("clear", "hud")
        Lesson._ptr("clear", "highlight")
        Lesson._ptr("clear", "drag")
        if step.drag then
            local ok, dr = pcall(Lesson._v, step.drag, cur.ctx)
            if ok and type(dr) == "table" then
                local g = Lesson._v(dr.piece, cur.ctx)
                local to = Lesson._v(dr.to, cur.ctx)
                if g and to then
                    Lesson._ptr("drag", g, to[1], to[2], { radius = dr.radius })
                end
            end
        end
        local ok, spec = pcall(Lesson._v, step.point, cur.ctx)
        -- A drag step's arrow marks the PIECE to grab; the ghost base and the
        -- green ring already mark where it goes (live 2026-12-14: an arrow on
        -- the destination left the piece itself unmarked).
        local piece = nil
        if step.drag then
            local okd, dr = pcall(Lesson._v, step.drag, cur.ctx)
            piece = okd and type(dr) == "table" and Lesson._v(dr.piece, cur.ctx) or nil
        end
        if piece and not (ok and type(spec) == "table" and spec.kind ~= "point") then
            Lesson._ptr("at_object", piece)
        elseif ok and type(spec) == "table" then
            Lesson._apply_point(spec, cur.ctx)
        end
    end

    ---One `point` spec -> one Pointer call.
    function Lesson._apply_point(spec, ctx)
        local kind = spec.kind
        if kind == "unit" then
            local g = Lesson.H.guid(Lesson._v(spec.unit, ctx))
            if g then
                Lesson._ptr("at_object", g, spec.opts)
            end
        elseif kind == "object" then
            local g = Lesson._v(spec.guid, ctx)
            if g then
                Lesson._ptr("at_object", g, spec.opts)
            end
        elseif kind == "die" then
            local g = Lesson.H.die_guid(spec.seat or Lesson.SEAT)
            if g then
                Lesson._ptr("at_object", g, spec.opts)
            end
        elseif kind == "hud" then
            Lesson._ptr("hud", Lesson._v(spec.id, ctx), spec.opts)
        elseif kind == "hand_card" then
            local g = Lesson._v(spec.guid, ctx)
            if g then
                Lesson._ptr("highlight", g, spec.color)
            end
        elseif kind == "point" then
            local at = Lesson._v(spec.at, ctx)
            if at then
                Lesson._ptr("at_point", at[1], at[2], spec.opts)
            end
        end
    end

    ---Frame the step: Player.lookAt on the human's seat. A camera that does not
    ---move (the chat box has focus) is no error.
    function Lesson._camera(cam, ctx)
        if cam == nil then
            return
        end
        local ok, c = pcall(Lesson._v, cam, ctx)
        local pl = Lesson.human_player()
        if ok and type(c) == "table" and pl ~= nil then
            pcall(function()
                pl.lookAt(c)
            end)
        end
    end

    function Lesson._play_voice(key)
        if not Lesson.voice or type(key) ~= "string" or Lesson.AUDIO_BASE == "" then
            return false
        end
        local mp = rawget(_G, "MusicPlayer")
        if mp == nil then
            return false
        end
        return pcall(function()
            mp.setCurrentAudioclip({ url = Lesson.AUDIO_BASE .. key .. ".mp3", title = "Lesson: " .. key })
            mp.play()
        end)
    end

    -- =====================================================================
    -- Panels (XML in ui.lua: engineLessonCaption, engineLessonPanel,
    -- engineLessonOffer)
    -- =====================================================================

    Lesson.MAX_LIST_STEPS = 12

    function Lesson.show_panels(on)
        Lesson._set("engineLessonCaption", "active", on and "true" or "false")
        if not on then
            Lesson._set("engineLessonInput", "active", "false")
        end
        Lesson._set("engineLessonPanel", "active", on and "true" or "false")
        if on then
            Lesson.paint_fold()
        end
    end

    ---Paint the caption (the current step, or `text` over it) and the list.
    function Lesson.paint(text)
        local cur = Lesson._cur
        local title, body = "Lesson", ""
        if Lesson.mode == "boot" or Lesson.mode == "ff" then
            local ch = Lesson.target and Lesson.CHAPTERS[Lesson.target]
            title = "Preparing the table"
            body = "Setting up chapter " .. tostring(Lesson.target or 0) .. ": " .. tostring(ch and ch.title or "")
        elseif cur and Lesson.mode == "teach" then
            title = cur.step.title or ""
            body = cur.step.caption or ""
        elseif Lesson.mode == "end" then
            title = "Lesson complete"
            body = "That is all the lessons written so far.\nPlay on, or replay a chapter."
        end
        if text then
            body = text
        end
        Lesson._set("engineLessonCaptionTitle", "text", title)
        Lesson._set("engineLessonCaptionBody", "text", body)
        Lesson.paint_input(cur and Lesson.mode == "teach" and Lesson.input_of(cur) or nil)
        Lesson.paint_list()
    end

    ---The kind of input a step asks for, for the picture beside the caption:
    ---"lclick" | "ldrag" | "rdrag" | "wheel" | "hover" | "watch" | "key:<cap>".
    ---A step may name it (`input`); otherwise it follows from its pointer.
    ---@return string|nil
    function Lesson.input_of(cur)
        local step = cur.step
        if step.watch and not cur.watch_done then
            return "watch"
        end
        if step.input then
            return step.input
        end
        if step.drag then
            return "ldrag"
        end
        if step.point then
            return "lclick"
        end
        return nil
    end

    Lesson.INPUT_LABEL = {
        lclick = "CLICK",
        ldrag = "DRAG",
        rdrag = "HOLD + MOVE",
        wheel = "WHEEL",
        hover = "POINT AT IT",
        watch = "WATCH",
    }

    ---Paint the input picture: the mouse with its active part gold, or a key
    ---cap. nil hides it.
    function Lesson.paint_input(kind)
        if kind == nil then
            Lesson._set("engineLessonInput", "active", "false")
            return
        end
        local key = string.match(kind, "^key:(.+)$")
        local gold, idle = "#F0C85A", "#7A7476"
        Lesson._set("engineLessonInput", "active", "true")
        Lesson._set("engineLessonKeyBox", "active", key and "true" or "false")
        Lesson._set("engineLessonMouse", "active", (key or kind == "watch") and "false" or "true")
        if key then
            Lesson._set("engineLessonKey", "text", key)
        end
        Lesson._set("engineLessonMouseL", "color", (kind == "lclick" or kind == "ldrag") and gold or idle)
        Lesson._set("engineLessonMouseR", "color", (kind == "rdrag") and gold or idle)
        Lesson._set("engineLessonMouseW", "color", (kind == "wheel") and gold or "#141012")
        Lesson._set("engineLessonInputLabel", "text", key and "PRESS" or (Lesson.INPUT_LABEL[kind] or ""))
    end

    ---Frame a step that names no camera: look at what its pointer marks, from
    ---the human's side. A HUD target or no target leaves the view alone.
    function Lesson._auto_camera(cur)
        local step = cur.step
        local ok, spec = pcall(Lesson._v, step.point, cur.ctx)
        if not ok or type(spec) ~= "table" then
            return
        end
        local x, z = nil, nil
        pcall(function()
            local g = nil
            if spec.kind == "unit" then
                g = Lesson.H.guid(Lesson._v(spec.unit, cur.ctx))
            elseif spec.kind == "object" or spec.kind == "hand_card" then
                g = Lesson._v(spec.guid, cur.ctx)
            elseif spec.kind == "die" then
                g = Lesson.H.die_guid(spec.seat or Lesson.SEAT)
            elseif spec.kind == "point" then
                local at = Lesson._v(spec.at, cur.ctx)
                x, z = at and at[1], at and at[2]
            end
            if g and spec.kind ~= "hand_card" then
                local p = getObjectFromGUID(g).getPosition()
                x, z = p.x, p.z
            end
        end)
        local span = 0
        if step.drag then
            local okd, dr = pcall(Lesson._v, step.drag, cur.ctx)
            local to = okd and type(dr) == "table" and Lesson._v(dr.to, cur.ctx) or nil
            local pg = okd and type(dr) == "table" and Lesson._v(dr.piece, cur.ctx) or nil
            pcall(function()
                local p = getObjectFromGUID(pg).getPosition()
                x, z = p.x, p.z
            end)
            if to and x and z then
                span = math.sqrt((to[1] - x) ^ 2 + (to[2] - z) ^ 2)
                x, z = (x + to[1]) / 2, (z + to[2]) / 2
            end
        end
        if x == nil or z == nil then
            return
        end
        -- The caption bar covers the lower middle of the screen, so the view
        -- aims a little nearer the viewer than the target: the target then
        -- sits in the upper half, clear of the bar (live 2026-12-14: a piece
        -- under the bar could not be grabbed).
        local yaw = Lesson.H.seat_yaw() or 0
        local back = Lesson.AUTO_CAMERA_BACK
        x = x - math.sin(math.rad(yaw)) * back
        z = z - math.cos(math.rad(yaw)) * back
        Lesson._camera({
            position = { x = x, y = 1, z = z },
            pitch = 55,
            yaw = yaw,
            distance = Lesson.AUTO_CAMERA_DISTANCE + span * 1.2,
        }, cur.ctx)
    end
    Lesson.AUTO_CAMERA_DISTANCE = 16
    Lesson.AUTO_CAMERA_BACK = 3.5

    ---The step list of the current chapter: ticks, the marker, the rest.
    ---@return string
    function Lesson.list_text()
        local i = (Lesson.mode == "teach" or Lesson.mode == "end") and Lesson.chapter or Lesson.target
        local ch = i and Lesson.CHAPTERS[i]
        if ch == nil then
            return ""
        end
        local done = Lesson._done[i] or {}
        local lines = {}
        local cur = Lesson._cur
        for _, s in ipairs(ch.steps) do
            if s.ff ~= false or ch.written then
                local mark = "   "
                if done[s.id] then
                    mark = "[x] "
                elseif cur and cur.step == s then
                    mark = ">  "
                end
                lines[#lines + 1] = mark .. tostring(s.title or s.id)
                if #lines >= Lesson.MAX_LIST_STEPS then
                    break
                end
            end
        end
        return table.concat(lines, "\n")
    end

    function Lesson.paint_list()
        local i = Lesson.chapter or Lesson.target
        Lesson._set(
            "engineLessonChapterTitle",
            "text",
            "Chapter " .. tostring(i or 0) .. ": " .. tostring(Lesson.CHAPTER_TITLES[i or 0] or "")
        )
        Lesson._set("engineLessonSteps", "text", Lesson.list_text())
        for k = 0, Lesson.LAST_CHAPTER do
            local ch = Lesson.CHAPTERS[k]
            local written = ch ~= nil and ch.written == true
            local label = tostring(k) .. " " .. tostring(Lesson.CHAPTER_TITLES[k])
            if not written then
                label = label .. " (coming)"
            elseif k == i then
                label = "> " .. label
            end
            Lesson._set("engineLessonCh" .. k, "text", label)
            Lesson._set("engineLessonCh" .. k, "textColor", written and "#E8E0D0" or "#6E6668")
        end
        Lesson._set("engineLessonVoiceBtn", "text", Lesson.voice and "Voice: on" or "Voice: off")
    end

    function Lesson.paint_fold()
        Lesson._set("engineLessonBody", "active", Lesson.list_open and "true" or "false")
        Lesson._set("engineLessonPanel", "height", Lesson.list_open and "470" or "44")
        Lesson._set("engineLessonFoldBtn", "text", Lesson.list_open and "Hide" or "Steps")
    end

    ---The offer panel: "end" (chapter done: Play on / Replay), "resume" (after
    ---a reload: Continue chapter N / Play on), nil hides it.
    function Lesson.show_offer(kind, chapter)
        Lesson._offer_kind = kind
        if kind == nil then
            Lesson._set("engineLessonOffer", "active", "false")
            return
        end
        local text, b1
        if kind == "resume" then
            text = "You were in lesson chapter " .. tostring(chapter) .. ". Continue it?"
            b1 = "Continue chapter " .. tostring(chapter)
        else
            text = "Chapter " .. tostring(chapter) .. " is done. Play on against the Easy bot, or replay it."
            b1 = "Replay chapter"
        end
        Lesson._set("engineLessonOfferText", "text", text)
        Lesson._set("engineLessonOfferBtn1", "text", b1)
        Lesson._set("engineLessonOfferBtn2", "text", "Play on")
        Lesson._set("engineLessonOffer", "active", "true")
    end

    -- =====================================================================
    -- Persistence: the chapter index rides in the save (main.lua onSave)
    -- =====================================================================

    ---@return table|nil
    function Lesson.save_fields()
        if Lesson.on and (Lesson.chapter or Lesson.target) then
            return { chapter = (Lesson.mode == "teach") and Lesson.chapter or Lesson.target }
        end
        if Lesson._offer ~= nil then
            return { chapter = Lesson._offer }
        end
        return nil
    end

    ---A reloaded save that was in a lesson: offer to continue it (a restart and
    ---a fast-forward to that chapter); the bot holds meanwhile.
    function Lesson.after_load(rec)
        if type(rec) ~= "table" or type(rec.chapter) ~= "number" then
            return false
        end
        Lesson._offer = rec.chapter
        Lesson.show_offer("resume", rec.chapter)
        return true
    end

    -- =====================================================================
    -- The lesson's own buttons (XmlUI onClick: (player, value, id))
    -- =====================================================================

    function Lesson.on_skip()
        Lesson.skip()
    end

    function Lesson.on_replay()
        local i = Lesson.chapter or Lesson.target or 0
        Lesson.start_chapter(i)
    end

    function Lesson.on_voice()
        Lesson.voice = not Lesson.voice
        if not Lesson.voice then
            local mp = rawget(_G, "MusicPlayer")
            if mp ~= nil then
                pcall(function()
                    mp.pause()
                end)
            end
        end
        Lesson.paint_list()
    end

    function Lesson.on_fold()
        Lesson.list_open = not Lesson.list_open
        Lesson.paint_fold()
    end

    function Lesson.on_chapter(i)
        local ch = Lesson.CHAPTERS[i]
        if ch and ch.written then
            Lesson.start_chapter(i)
        end
    end

    function Lesson.on_offer(btn)
        local kind, offer = Lesson._offer_kind, Lesson._offer
        Lesson.show_offer(nil)
        if btn == 1 then
            local i = (kind == "resume") and offer or (Lesson.chapter or 0)
            Lesson._offer = nil
            Lesson.start_chapter(i)
            return
        end
        -- Play on: the lesson ends, the game goes on against the Easy bot.
        Lesson._offer = nil
        Lesson.stop()
    end
end

-- XmlUI / TTS globals (the start handler, setupLessons, is in setup_compat.lua).
function onLessonSkip(_player)
    Lesson.on_skip()
end
function onLessonReplay(_player)
    Lesson.on_replay()
end
function onLessonVoice(_player)
    Lesson.on_voice()
end
function onLessonFold(_player)
    Lesson.on_fold()
end
function onLessonExit(_player)
    Lesson.stop()
end
function onLessonOffer1(_player)
    Lesson.on_offer(1)
end
function onLessonOffer2(_player)
    Lesson.on_offer(2)
end
for k = 0, Lesson.LAST_CHAPTER do
    _G["onLessonCh" .. k] = function(_player)
        Lesson.on_chapter(k)
    end
end

---TTS: the object under a player's pointer changed (nil when none). Inert
---outside a lesson; chapter 0's "read a card" step listens to it.
function onObjectHover(player_color, hovered_object)
    if not (Lesson and Lesson.on) then
        return
    end
    local guid = nil
    if hovered_object ~= nil then
        pcall(function()
            guid = hovered_object.getGUID()
        end)
    end
    Lesson.notify("hover", { guid = guid, color = player_color })
end
