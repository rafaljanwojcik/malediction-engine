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
    Lesson.AUDIO_BASE = "https://raw.githubusercontent.com/rafaljanwojcik/malediction-tutorial-voice/main/lessons/"
    Lesson.voice = true
    Lesson.list_open = true

    ---S251: the two lines of the turn state (Lesson.turn), said once per
    ---stretch: when the lesson starts playing a part, and when the player's
    ---turn comes back. Short, so a watched part is not held up by them.
    Lesson.VOICE_WATCH = { key = "lesson_watch", say = "Watch this part." }
    Lesson.VOICE_TURN = { key = "lesson_your_turn", say = "Your turn." }
    ---Are those two lines spoken? Off since 2026-12-16 (owner's playtest:
    ---said at every hand-over they sound odd). The banner, its colours and the
    ---pointer's pulse carry the turn state; the steps' own narration and the
    ---"the lesson answers this for you" lines are still spoken.
    Lesson.VOICE_CUES = false
    ---How long a line is taken to last: its words at this pace, plus a pad.
    ---The game's one music player cannot say when a clip ends, so the next
    ---line waits this long (Lesson._play_voice).
    Lesson.VOICE_WPS = 2.6
    Lesson.VOICE_PAD_S = 0.6
    ---A clip still being fetched ("Loading") holds its line this long at
    ---most; a missing clip then counts as played.
    Lesson.VOICE_LOAD_CAP_S = 4
    ---A watched beat waits at most this long for the line before it.
    Lesson.VOICE_WAIT_CAP_S = 15
    ---A WATCH stretch with no line of its own (the table settling, a held
    ---step) says the watch line once it has lasted this long.
    Lesson.WATCH_SAY_AFTER_S = 1.5

    ---S251: the banner over the step card (engineLessonTurn): its colours
    ---by state, and its texts.
    Lesson.TURN_LOOK = {
        watch = { color = "#2F6FB5", text_color = "#FFFFFF", outline = "#6FA8E8" },
        act = { color = "#F0C85A", text_color = "#141012", outline = "#F0C85A" },
        done = { color = "#7FD88A", text_color = "#141012", outline = "#7FD88A" },
    }
    Lesson.WATCH_TEXT = {
        beats = "The lesson plays this part. Your turn comes next.",
        -- A run of watched steps that ends the chapter (no turn follows it).
        beats_end = "The lesson plays this part. Please watch.",
        setup = "The lesson is setting up the table. Please wait.",
        auto = "The lesson answers this for you. Your turn comes next.",
        busy = "The lesson is moving things on the table. Please wait.",
    }
    Lesson.ACT_TEXT = {
        point = "Do what the arrow shows.",
        next = "Have a look, then press Next.",
        plain = "Read the step below and do it.",
        done = "Done. Press Next to go on.",
        -- Folded to the header (fold 2): the step card and Next are hidden.
        folded = "Press Show to see the step.",
        folded_done = "Done. Press Show, then Next.",
    }
    ---The refusal line while the lesson plays a part (or sets the table up).
    Lesson.WAIT_LINE = "Wait: the lesson is showing this part."
    Lesson.WAIT_LINE_SETUP = "Wait: the lesson is setting up the table."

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
        initiative_bid_holder = "btn1", -- forfeit (never raised: the challenger passes)
        deploy_equip_select = "btn1", -- done
        concurrent_trigger_side = "btn1",
        concurrent_trigger_order = "btn1",
        retaliation_offer = "btn1", -- retaliate
        swift_reaction = "btn2", -- pass
        proactive_swift_window = "btn2", -- pass
        andravons_protection = "btn1", -- decline (chapter 3 teaches it)
        die_roll = "roll",
        setup_bid_tiebreak_roll = "roll",
        -- Both turn-order prompts are remapped at render time
        -- (UI_Decision._show_deploy_order / _show_action_first_activator):
        -- btn1 = the initiative HOLDER goes first, btn2 = the other seat.
        -- Measured live 2026-12-14: a fixed "btn1" made Blue deploy first.
        -- The human (Red) deploys first; Blue activates first in every round
        -- of the scripted game (chapter 3 opens on Blue's turn).
        deploy_order = function(d)
            return (d.player_key == Lesson.SEAT) and "btn1" or "btn2"
        end,
        action_first_activator = function(d)
            return (d.player_key == Lesson.OPP) and "btn1" or "btn2"
        end,
        -- The setup bid's winner (the human, chapter 1) takes the corner.
        setup_bid_choice = "btn1",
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
    ---TERRAIN ORDER: Red places first. A setup-bid tie (never: Red bids
    ---dearer): Red wins it.
    Lesson.DICE = {
        ["TERRAIN ORDER"] = { player1 = 20, player2 = 1 },
        setup_bid_tiebreak_roll = { player1 = 20, player2 = 1 },
        die_roll = { player1 = 10, player2 = 10 },
    }

    ---The scripted game's cards: at the opening shuffle (which a lesson skips,
    ---phases.lua) each seat's LOGICAL deck gets these on top, in this order.
    ---The physical draw finds each card by name (Bridge.draw_card), so the
    ---physical deck's order does not matter. 7 make the opening hand; the rest
    ---are the round-2 and round-3 draws (2 a round). Names from CARD_DB, each
    ---in that seeker's deck box (scripts/bot_match/seeker_decks.lua).
    Lesson.DECK_TOPS = {
        player1 = { -- Sigrith: opening hand
            "Knight of Astaris", -- ch2: the second unit (cost 5, melee, Speed 5)
            "Great Shield", -- ch2: the item (cost 1), on the Knight
            "Answer the Call", -- ch1: the bid (printed cost 2 beats Blue's 1)
            "Healing Light", -- ch5 (planned): the channel spell
            "Ward of Valcaris", -- ch5 (planned): the swift reaction
            "Citadel Crossbowman",
            "Rites of Might",
            -- round 2 draws
            "Healing Light",
            "Shield of Andravos",
            -- round 3 draws
            "Valcarist Priest",
            "Answer the Call",
        },
        player2 = { -- Auric: opening hand (no swift: the bot seat answers none)
            "Cabra Mauler", -- ch2: the second unit (cost 4, melee)
            "Barter", -- ch1: the bid (printed cost 1)
            "Horned Helmet",
            "Rebounding Throw",
            "Call to Arms",
            "Twinblades Skirmisher",
            "Valorous Command",
            -- round 2 draws
            "Primal Totem",
            "Feral Gauntlets",
            -- round 3 draws
            "Barter",
            "Call to Arms",
        },
    }

    ---phases.lua's opening-shuffle hook: no shuffle; DECK_TOPS on top of the
    ---logical deck instead (one copy each, by name; a name the deck lacks is
    ---said and skipped). Returns true (the shuffle is "done").
    ---@param pk string
    ---@return boolean
    function Lesson.on_opening_shuffle(pk)
        local p = State.players and State.players[pk]
        local tops = Lesson.DECK_TOPS[pk]
        if not (p and type(p.deck) == "table" and tops) then
            return true
        end
        local rest = {}
        for i = 1, #p.deck do
            rest[i] = p.deck[i]
        end
        local top = {}
        for _, name in ipairs(tops) do
            local found = nil
            for i = 1, #rest do
                if rest[i] == name then
                    found = i
                    break
                end
            end
            if found then
                top[#top + 1] = name
                table.remove(rest, found)
            else
                Lesson._say("[Lesson] " .. tostring(pk) .. "'s deck has no " .. tostring(name) .. ".")
            end
        end
        for _, name in ipairs(rest) do
            top[#top + 1] = name
        end
        for i = 1, #top do
            p.deck[i] = top[i]
        end
        return true
    end

    -- =====================================================================
    -- Session state (never saved except the chapter index, see save_fields)
    -- =====================================================================

    ---Reset the per-run state.
    function Lesson._reset_run()
        -- The loading bar starts again with each run (and is hidden until
        -- the next preparation paints it).
        Lesson._load_pct = nil
        if Lesson._set then -- not yet defined at the first call (file load)
            Lesson._set("engineLessonLoad", "active", "false")
        end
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
        Lesson.unplanned_log = {}
        Lesson._carrying = 0
        -- S251: the turn state and the voice slot.
        Lesson._turn = "idle"
        Lesson._turn_t = 0
        Lesson._turn_said = false
        Lesson._turn_due = false
        Lesson._turn_hid = nil
        Lesson._turn_painted = nil
        Lesson._auto_d = nil
        Lesson._turn_pushed = nil
        Lesson._vo = nil
        Lesson._vo_queue = {}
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
        Lesson.assign_voices(ch)
        Lesson.CHAPTERS[ch.index] = ch
        return ch
    end

    ---S251: every captioned step's voice key, from chapter + step id
    ---("ch3_move"), so no chapter can forget one; a done caption's
    ---("ch0_roll_done"); a watched beat's ("ch1_opp_roll_2"), except a beat
    ---that shows the same caption again (it is not said twice). A key a
    ---chapter names itself is kept.
    ---@param ch table
    function Lesson.assign_voices(ch)
        local pre = "ch" .. tostring(ch.index) .. "_"
        for _, s in ipairs(ch.steps or {}) do
            if s.caption ~= nil and s.voice == nil and s.id ~= nil then
                s.voice = pre .. tostring(s.id)
            end
            if s.done_caption ~= nil and s.done_voice == nil and s.voice ~= nil then
                s.done_voice = s.voice .. "_done"
            end
            local last = nil
            for k, b in ipairs(s.watch or {}) do
                if b.caption ~= nil and b.caption ~= last and b.voice == nil and s.voice ~= nil then
                    b.voice = s.voice .. "_" .. tostring(k)
                end
                if b.caption ~= nil then
                    last = b.caption
                end
            end
        end
    end

    ---The line a step says when it opens: its own, except a watched step
    ---whose first beat says one (the beat's line is said in the step's place;
    ---with the voice on, the beat, its caption and its line wait for a line
    ---still being said, Lesson._next_beat).
    ---@return string|nil
    function Lesson.step_opens_voice(step)
        if step == nil then
            return nil
        end
        local b1 = step.watch and step.watch[1]
        if b1 ~= nil and b1.voice ~= nil then
            return nil
        end
        return step.voice
    end

    ---The voice key of the lesson's note when it answers the player's prompt
    ---of type `t` (Lesson.AUTO_NOTE).
    function Lesson.auto_voice_key(t)
        return "lesson_auto_" .. tostring(t)
    end

    ---A caption as one spoken line (no line breaks). (A field, not a local:
    ---the module body spends none of the build's shared local budget.)
    function Lesson._flat(s)
        local out = string.gsub(tostring(s or ""), "%s*\n%s*", " ")
        return out
    end

    ---S251: every narration line, in teaching order: { key, chapter, step,
    ---beat, text } (scripts/lesson_voice_manifest.py writes them out; the
    ---clips are made from it). A step's text is its `say`, else its title and
    ---caption. Then the lesson's own lines (watch, your turn, the answers it
    ---gives for the player). `chapters` (a list of indices) defaults to the
    ---written chapters 0 .. LAST_CHAPTER.
    ---@param chapters integer[]|nil
    ---@return table[]
    function Lesson.voice_lines(chapters)
        local rows = {}
        local function add(key, chapter, step, beat, text)
            rows[#rows + 1] = { key = key, chapter = chapter, step = step, beat = beat, text = Lesson._flat(text) }
        end
        local list = chapters
        if list == nil then
            list = {}
            for i = 0, Lesson.LAST_CHAPTER do
                local ch = Lesson.CHAPTERS[i]
                if ch and ch.written then
                    list[#list + 1] = i
                end
            end
        end
        for _, i in ipairs(list) do
            local ch = Lesson.CHAPTERS[i]
            for _, s in ipairs((ch and ch.steps) or {}) do
                local k = Lesson.step_opens_voice(s)
                if k then
                    add(k, i, s.id, nil, s.say or (tostring(s.title or "") .. ". " .. Lesson._flat(s.caption)))
                end
                if s.done_voice then
                    add(s.done_voice, i, s.id, nil, s.done_say or s.done_caption)
                end
                for bi, b in ipairs(s.watch or {}) do
                    if b.voice then
                        add(b.voice, i, s.id, bi, b.say or b.caption)
                    end
                end
            end
        end
        if chapters == nil then
            add(Lesson.VOICE_WATCH.key, nil, nil, nil, Lesson.VOICE_WATCH.say)
            add(Lesson.VOICE_TURN.key, nil, nil, nil, Lesson.VOICE_TURN.say)
            local types = {}
            for t, _ in pairs(Lesson.AUTO_NOTE or {}) do
                types[#types + 1] = t
            end
            table.sort(types)
            for _, t in ipairs(types) do
                add(Lesson.auto_voice_key(t), nil, nil, nil, Lesson.AUTO_NOTE[t])
            end
        end
        return rows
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
    Lesson.trace = {}
    function Lesson.call(name, ...)
        local tr = Lesson.trace
        local d = State and State.pending_decision
        local cur = Lesson._cur
        tr[#tr + 1] = tostring(name)
            .. " on "
            .. tostring(d and d.type)
            .. "/"
            .. tostring(d and d.player_key)
            .. " in "
            .. tostring(cur and cur.step and cur.step.id)
        if #tr > 60 then
            table.remove(tr, 1)
        end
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

    ---Where a mover ends in base contact with the target, `gap` inches rim to
    ---rim (short of overlapping). `side` nil: on the line target -> mover.
    ---`side` "left" / "right": beside the target AS SEEN FROM THE HUMAN'S SEAT
    ---(same depth), so the mover's health bar never covers the target's
    ---buttons; "side" picks the one of the two nearer the mover.
    function Lesson.H.contact_spot(mover_uid, target_uid, gap, side)
        local t, m = Lesson.H.xz(target_uid), Lesson.H.xz(mover_uid)
        if not (t and m) then
            return nil
        end
        local off = Lesson.H.radius(mover_uid) + Lesson.H.radius(target_uid) + (gap or 0.2)
        if side ~= nil then
            local r = Lesson.H.right_vec()
            local right = { t[1] + r[1] * off, t[2] + r[2] * off }
            local left = { t[1] - r[1] * off, t[2] - r[2] * off }
            if side == "right" then
                return right
            elseif side == "left" then
                return left
            end
            return (Lesson.H.dist(right, m) <= Lesson.H.dist(left, m)) and right or left
        end
        local dx, dz = m[1] - t[1], m[2] - t[2]
        local len = math.sqrt(dx * dx + dz * dz)
        if len < 1e-6 then
            return nil
        end
        return { t[1] + dx / len * off, t[2] + dz / len * off }
    end

    ---The viewer's forward {x, z} (away from the human's seat, across the
    ---table) and right vectors, from the seat's camera yaw.
    function Lesson.H.forward_vec()
        local y = math.rad(Lesson.H.seat_yaw() or 0)
        return { math.sin(y), math.cos(y) }
    end
    function Lesson.H.right_vec()
        local y = math.rad(Lesson.H.seat_yaw() or 0)
        return { math.cos(y), -math.sin(y) }
    end

    ---Is a point clear of every unit's base by `clear` inches (and on the mat)?
    function Lesson.H.spot_free(p, clear)
        local bb = Config and Config.BATTLEFIELD_BOUNDS
        if bb and (p[1] < bb.min_x + 1 or p[1] > bb.max_x - 1 or p[2] < bb.min_z + 1 or p[2] > bb.max_z - 1) then
            return false
        end
        for uid, _ in pairs(State.units or {}) do
            local q = Lesson.H.xz(uid)
            if q and Lesson.H.dist(p, q) < Lesson.H.radius(uid) + (clear or 1) then
                return false
            end
        end
        return true
    end

    ---A free spot about `dist` inches from point `at` on the viewer's side
    ---(toward the human's seat), turning left / right until one is free.
    function Lesson.H.near_spot(at, dist)
        local f = Lesson.H.forward_vec()
        for _, deg in ipairs({ 0, 35, -35, 70, -70, 110, -110 }) do
            local a = math.rad(deg)
            local bx, bz = -f[1], -f[2]
            local x = bx * math.cos(a) - bz * math.sin(a)
            local z = bx * math.sin(a) + bz * math.cos(a)
            local p = { at[1] + x * dist, at[2] + z * dist }
            if Lesson.H.spot_free(p, 1) then
                return p
            end
        end
        return { at[1] - f[1] * dist, at[2] - f[2] * dist }
    end

    ---Frame a few points {x, z} from the human's side: aimed between them, a
    ---little nearer the viewer (the caption bar covers the lower middle), far
    ---enough for all of them.
    function Lesson.H.frame(points, ctx)
        local n, sx, sz = 0, 0, 0
        for _, p in ipairs(points or {}) do
            if p then
                n = n + 1
                sx, sz = sx + p[1], sz + p[2]
            end
        end
        if n == 0 then
            return false
        end
        local cx, cz = sx / n, sz / n
        local span = 0
        for _, p in ipairs(points) do
            if p then
                span = math.max(span, Lesson.H.dist(p, { cx, cz }) * 2)
            end
        end
        local f = Lesson.H.forward_vec()
        local back = Lesson.AUTO_CAMERA_BACK or 3.5
        Lesson._camera({
            position = { x = cx - f[1] * back, y = 1, z = cz - f[2] * back },
            pitch = 55,
            yaw = Lesson.H.seat_yaw() or 0,
            distance = (Lesson.AUTO_CAMERA_DISTANCE or 16) + span * 1.2,
        }, ctx)
        return true
    end

    ---A roll step (`roll_at = fn(ctx) -> attacker_uid, target_uid`, and an
    ---optional `roll_seat`): the seat's die glides to a free spot about
    ---DIE_NEAR inches from the attacker on the viewer's side, and the view
    ---frames attacker, target and die.
    Lesson.DIE_NEAR = 2.5
    function Lesson.die_to_action(cur, pk)
        local step = cur.step
        local ok, a, t = pcall(step.roll_at, cur.ctx)
        if not ok then
            return false
        end
        pk = pk or step.roll_seat or Lesson.SEAT
        local pa, pt = Lesson.H.xz(a), Lesson.H.xz(t)
        if not pa then
            return false
        end
        local spot = Lesson.H.near_spot(pa, Lesson.H.radius(a) + Lesson.DIE_NEAR)
        local die = Lesson.H.die(pk)
        if die ~= nil then
            pcall(function()
                die.setPositionSmooth({ spot[1], 2, spot[2] }, false, true)
            end)
        end
        return Lesson.H.frame({ pa, pt, spot }, cur.ctx)
    end

    ---Instantly put seat `pk`'s die beside unit `uid` (a watched roll).
    function Lesson.H.die_beside(pk, uid)
        local p = Lesson.H.xz(uid)
        local die = Lesson.H.die(pk)
        if not (p and die) then
            return nil
        end
        local spot = Lesson.H.near_spot(p, Lesson.H.radius(uid) + Lesson.DIE_NEAR)
        pcall(function()
            die.setPosition({ spot[1], 2, spot[2] })
        end)
        return spot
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
            if smooth then
                Lesson._carrying = math.max((Lesson._carrying or 1) - 1, 0)
            end
            Lesson.call("onObjectDrop", nil, obj)
            if after then
                after()
            end
        end
        if smooth then
            -- A glide in progress: the self-repeating drivers wait for it
            -- (Lesson.keep_driving), or they would carry the piece twice.
            Lesson._carrying = (Lesson._carrying or 0) + 1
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
            if owner == Lesson.SEAT and Lesson.mode == "teach" then
                Lesson.note("Lesson die: turned to " .. tostring(v) .. ", so every lesson plays the same.", 7)
            end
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
        if Lesson.other_colour(detail) then
            return false -- only the lesson's human acts on the table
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
        local m = Lesson.mode
        local speaks = m == "teach" or m == "ff" or m == "boot"
        if speaks and not Lesson.SILENT[kind] and not Lesson.other_colour(detail) then
            -- S251: while the lesson plays a part there is no arrow to pulse
            -- at, and the line says to wait (owner, 2026-12-15).
            local watching = Lesson.turn() == "watch"
            if not watching then
                Lesson._ptr("pulse")
            end
            local t = Lesson._clock or 0
            if Lesson._last_refusal_t == nil or t - Lesson._last_refusal_t >= Lesson.REFUSE_LINE_GAP_S then
                Lesson._last_refusal_t = t
                local line
                if watching then
                    line = (m == "teach") and Lesson.WAIT_LINE or Lesson.WAIT_LINE_SETUP
                else
                    local cur = Lesson._cur
                    line = "Follow the arrow: " .. tostring(cur and cur.step.title or "the highlighted step") .. "."
                end
                Lesson._say(line, { r = 1, g = 0.8, b = 0.4 })
            end
        end
        return true
    end

    ---onObjectPickUp's call: refuse, and remember the piece so its drop puts it back.
    ---@param guid string
    ---@param color string|nil the picking seat's colour (nil: a script)
    function Lesson.refuse_pickup(guid, color)
        if Lesson.refuse("pickup", { guid = guid, color = color }) then
            if guid then
                Lesson._refused_pick[guid] = Lesson._clock or 0
            end
            return true
        end
        Lesson.notify("object_picked", { guid = guid, color = color })
        return false
    end

    ---Seconds a refused pickup's mark outlives its piece being put down.
    Lesson.REFUSED_PICK_S = 5

    ---Forget refused-pickup marks whose drop never came (TTS fires no drop for
    ---a piece a script moved, or one that was destroyed): a mark older than
    ---REFUSED_PICK_S (or any, `all`) whose piece is not in a hand right now.
    ---A piece still held keeps its mark, so its drop is still put back.
    ---@param all boolean
    function Lesson._expire_refused(all)
        local now = Lesson._clock or 0
        for guid, t in pairs(Lesson._refused_pick or {}) do
            if all or type(t) ~= "number" or now - t >= Lesson.REFUSED_PICK_S then
                local held = false
                local o = getObjectFromGUID and getObjectFromGUID(guid)
                if o then
                    pcall(function()
                        local c = o.held_by_color
                        held = c ~= nil and c ~= ""
                    end)
                end
                if not held then
                    Lesson._refused_pick[guid] = nil
                end
            end
        end
    end

    ---Is this input from a seat other than the lesson's human? (A coloured
    ---input only; a script's call carries no colour and is never "other".)
    function Lesson.other_colour(detail)
        local c = type(detail) == "table" and detail.color or nil
        if c == nil or c == "" or (Lesson._driving or 0) > 0 then
            return false
        end
        return c ~= Lesson.human_color()
    end

    ---onObjectDrop's call: true when the drop must be undone (the caller puts
    ---the piece back where it was picked up and returns). The pickup decides:
    ---a piece the guard let the player lift may be dropped (the step's own
    ---check then judges where), a refused one goes back.
    function Lesson.refuse_drop(guid)
        if guid and Lesson._refused_pick[guid] ~= nil then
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

    ---A `claims` entry: "type" (either seat) or "type@player1" (one seat).
    function Lesson.claim_matches(t, d)
        if t == d.type then
            return true
        end
        local ty, seat = string.match(t, "^(.-)@(.+)$")
        return ty == d.type and seat == Lesson.decision_seat(d)
    end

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
            if Lesson.claim_matches(t, d) then
                return true
            end
        end
        local b = cur.beat and step.watch and step.watch[cur.beat]
        for _, t in ipairs((b and b.claims) or {}) do
            if Lesson.claim_matches(t, d) then
                return true
            end
        end
        -- The step's own prompt (its `when` holds): in a fast-forward until
        -- the step has acted; while teaching, the human's prompt of a
        -- hands-on step always (live 2026-12-15: the incidental "Done" was
        -- pressed on the equip prompt while the player was to drag the item).
        local own = (Lesson.mode == "ff" and not cur.did)
            or (Lesson.mode == "teach" and step.watch == nil and Lesson.decision_seat(d) == Lesson.SEAT)
        if own and step.when then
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

    ---S251 fix round: `d` was to be answered by the lesson (Lesson._auto_d),
    ---and a step now claims it: it is the player's. The WATCH stretch, the
    ---note "the lesson answers for you" and its waiting line are taken back.
    function Lesson._drop_auto(d)
        if d == nil or Lesson._auto_d ~= d then
            return
        end
        Lesson._auto_d = nil
        local note = Lesson.AUTO_NOTE[d.type] or Lesson.AUTO_NOTE.default
        if Lesson._note == note then
            Lesson.note(nil)
        end
        Lesson._voice_unqueue(Lesson.auto_voice_key(Lesson.AUTO_NOTE[d.type] and d.type or "default"))
    end

    ---A decision was raised: point again, and answer it when it is an
    ---incidental prompt no step claims (the opponent's always; the human's only
    ---the types in INCIDENTAL, which never teach anything in this slice).
    function Lesson._on_decision_set(d)
        if type(d) ~= "table" or (Lesson.mode ~= "teach" and Lesson.mode ~= "ff") then
            return
        end
        if Lesson._claims(Lesson._cur, d) then
            Lesson._drop_auto(d)
            return
        end
        local word = Lesson._incidental(d)
        local paced = Lesson.mode == "teach"
        local delay = paced and Lesson.PACE_S or (word and Lesson.FF_STEP_S or Lesson.UNPLANNED_FF_S)
        if paced and word and Lesson.decision_seat(d) == Lesson.SEAT then
            -- The lesson presses a button of the HUMAN's prompt: it says so
            -- first and takes its time (owner, 2026-12-15: "why are buttons
            -- being pressed for me").
            delay = Lesson.HUMAN_PACE_S
            Lesson.note(Lesson.AUTO_NOTE[d.type] or Lesson.AUTO_NOTE.default, delay + 2.5)
            -- S251: a WATCH stretch until this prompt is gone (Lesson.turn).
            Lesson._auto_d = d
        end
        local tries = 0
        local function try()
            if State.pending_decision ~= d or (Lesson.mode ~= "teach" and Lesson.mode ~= "ff") then
                return
            end
            -- Between two chapters (the table settling) no step is current:
            -- the next chapter's first step may claim it, so wait.
            if Lesson._cur == nil and tries < 30 then
                tries = tries + 1
                Lesson._after(0.3, try)
                return
            end
            if Lesson._claims(Lesson._cur, d) then
                Lesson._drop_auto(d)
                return
            end
            if word then
                Lesson.answer(d, word, paced)
            elseif Lesson.mode == "teach" and Lesson.humans_to_answer(d) then
                -- The human's own prompt, of a kind this chapter teaches: it
                -- waits for the human (or Skip step). Live 2026-12-14: with a
                -- 1.2 s default answer here the lesson staged cards and bid
                -- for a player who was still reading the caption.
                return
            else
                -- A prompt nothing in the script answers: said once, then the
                -- engine's own safe answer (Lesson.safe_answer).
                Lesson.unplanned(d)
            end
        end
        Lesson._after(delay, try)
    end

    ---Seconds the human's own prompt stays up before the lesson answers it.
    Lesson.HUMAN_PACE_S = 3
    ---What the lesson says when it answers a prompt of the human seat.
    Lesson.AUTO_NOTE = {
        default = "The lesson answers this question for you.",
        mulligan = "The lesson keeps this hand for you.",
        deploy_order = "The lesson answers for you: you deploy first.",
        action_first_activator = "The lesson answers for you: Blue acts first.",
        retaliation_offer = "The lesson answers for you: strike back.",
        swift_reaction = "The lesson passes on a reaction for you.",
        proactive_swift_window = "The lesson passes on a reaction for you.",
        andravons_protection = "The lesson declines this reaction for you.",
        die_roll = "The lesson rolls this die for you.",
        setup_bid_tiebreak_roll = "The lesson rolls this die for you.",
        deploy_equip_select = "The lesson answers for you: done equipping.",
        deploy_select = "The lesson answers for you: nothing more to deploy.",
        deployment_zone_choice = "The lesson picks your corner for you.",
        setup_bid_choice = "The lesson takes the corner choice for you.",
    }

    ---One line under the caption for `secs` seconds (what the lesson itself
    ---just did, or is about to do).
    function Lesson.note(text, secs)
        Lesson._note = text
        Lesson._set("engineLessonNote", "text", text or "")
        if text ~= nil then
            Lesson._after(secs or 4, function()
                if Lesson._note == text then
                    Lesson._note = nil
                    Lesson._set("engineLessonNote", "text", "")
                end
            end)
        end
    end

    ---Is `d` the human seat's prompt of a type the current chapter lists in
    ---`expects`? Such a prompt is never answered for the human while teaching.
    function Lesson.humans_to_answer(d)
        if d == nil or Lesson.decision_seat(d) ~= Lesson.SEAT then
            return false
        end
        local ch = Lesson.CHAPTERS[Lesson.chapter]
        for _, t in ipairs((ch and ch.expects) or {}) do
            if Lesson.claim_matches(t, d) then
                return true
            end
        end
        return false
    end

    ---Seconds a fast-forward leaves an unscripted prompt to its drivers before
    ---the safe answer.
    Lesson.UNPLANNED_FF_S = 2

    ---The seat a decision belongs to (a roll's roller).
    function Lesson.decision_seat(d)
        return (d and d.context and d.context.roll_for) or (d and d.player_key)
    end

    ---An unscripted prompt: one chat line (the human seat's: "[Lesson]
    ---unplanned prompt: <type>", which the self-playing test looks for), then
    ---the safe answer. Answered once per decision.
    function Lesson.unplanned(d)
        if Lesson._unplanned_done == d then
            return
        end
        Lesson._unplanned_done = d
        local who = Lesson.decision_seat(d)
        if who == Lesson.SEAT then
            Lesson.unplanned_log = Lesson.unplanned_log or {}
            table.insert(Lesson.unplanned_log, tostring(d.type))
            Lesson._say("[Lesson] unplanned prompt: " .. tostring(d.type), { r = 1, g = 0.6, b = 0.3 })
        else
            Lesson._say("[Lesson] opponent default for: " .. tostring(d.type), { r = 0.7, g = 0.7, b = 0.7 })
        end
        Lesson.safe_answer(d)
    end

    ---The engine's own safe answer for `d`: the bot's choice (decline / pass /
    ---end first, Bot.GENERIC), through the HUD's resolve as a bot answers.
    ---A roll is rolled. Nothing found: nothing done (the step's timeout says it).
    function Lesson.safe_answer(d)
        if State.pending_decision ~= d then
            return false
        end
        if d.type == "die_roll" or d.type == "setup_bid_tiebreak_roll" then
            return Lesson.answer(d, "roll", Lesson.mode == "teach")
        end
        local bot = rawget(_G, "Bot")
        if bot == nil or bot.choose == nil then
            return false
        end
        local ok, value = pcall(bot.choose, d)
        if not ok or value == nil then
            return false
        end
        return Lesson._drive(function()
            if bot._resolve then
                bot._resolve(value)
            else
                State.resolve_decision(value)
            end
        end)
    end

    ---Bot.tick's hold: the free bot does not play while a lesson runs, nor
    ---while the "continue the lesson?" offer is up after a reload.
    ---@return boolean
    function Lesson.bot_must_wait()
        -- An offer only holds the bot once it is on screen: after a reload the
        -- engine XML (declaring the panel hidden) goes in after onLoad's
        -- after_load, and an unseen offer would freeze the game for good.
        return Lesson.on == true or (Lesson._offer ~= nil and Lesson._offer_painted == true)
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
        Lesson.sync_turn()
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
            return step.watch ~= nil or step.confirm ~= nil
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
        if not Lesson.on or cur == nil or cur.leaving or cur.held then
            return
        end
        local done = Lesson._satisfied(cur)
        -- A step with `confirm` waits for the player's Next ("free": Next is
        -- there from the start; "after": once the task is done). Owner,
        -- 2026-12-15: a step that only shows something must not move on by
        -- itself. A fast-forward and Skip step do not wait.
        if cur.step.confirm and Lesson.mode == "teach" and not cur.confirmed then
            if done and not cur.shown_done then
                cur.shown_done = true
                cur.has_task = cur.step.expect ~= nil
                if cur.has_task then
                    Lesson._ptr("clear", "point")
                    Lesson._ptr("clear", "drag")
                    Lesson._ptr("clear", "highlight")
                    Lesson._ptr("clear", "hud")
                    Lesson.hud_tag(nil)
                end
                Lesson.paint()
                if cur.step.done_caption then
                    Lesson._play_voice(cur.step.done_voice)
                end
            end
            return
        end
        if done then
            Lesson._leave(cur)
        end
    end

    ---The Next button: go on from a `confirm` step (doing its task first, as
    ---Skip step would, when it is not done yet).
    function Lesson.next()
        local cur = Lesson._cur
        if not Lesson.on or cur == nil or Lesson.mode ~= "teach" or not cur.step.confirm then
            return false
        end
        cur.confirmed = true
        if not Lesson._satisfied(cur) then
            cur.did = true
            Lesson._drive(cur.step.do_it, cur.ctx)
        end
        Lesson._check()
        return true
    end

    ---A step that changes nothing in the game (the table-handling steps of
    ---chapter 0, a "look here" step): going back over it needs no new table.
    function Lesson.stateless(step)
        return step ~= nil and step.watch == nil and (step.ff == false or step.confirm == "free")
    end

    ---The Back button: the previous step again. Over a stateless step at
    ---once; otherwise the table is set up again and played forward to it.
    function Lesson.back()
        if not Lesson.on then
            return false
        end
        local ch_i = Lesson.chapter
        local st_i
        local ch = Lesson.CHAPTERS[ch_i or -1]
        if ch == nil then
            return false
        end
        if Lesson.mode == "end" then
            st_i = #ch.steps
        elseif Lesson.mode == "teach" and Lesson._cur ~= nil then
            st_i = Lesson.step_i - 1
        else
            return false
        end
        if st_i < 1 then
            repeat
                ch_i = ch_i - 1
                ch = Lesson.CHAPTERS[ch_i]
            until ch_i < 0 or (ch ~= nil and ch.written)
            if ch_i < 0 then
                return false
            end
            st_i = #ch.steps
        elseif Lesson.mode == "teach" and Lesson.stateless(ch.steps[st_i]) then
            local cur = Lesson._cur
            cur.leaving = true
            if cur.step.on_exit then
                pcall(cur.step.on_exit, cur.ctx)
            end
            Lesson._forced = {}
            Lesson._unlock_pieces()
            Lesson._expire_refused(true)
            Lesson._ptr("clear")
            Lesson.hud_tag(nil)
            Lesson._cur = nil
            local done = Lesson._done[ch_i]
            if done then
                done[ch.steps[st_i].id] = nil
            end
            Lesson.step_i = st_i
            Lesson._enter()
            return true
        end
        Lesson.start(Lesson.human_player(), ch_i, st_i)
        return true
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
        Lesson._expire_refused(true)
        Lesson._ptr("clear")
        Lesson.hud_tag(nil)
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
            Lesson._finish_chapter()
            return
        end
        if
            Lesson.mode == "ff"
            and Lesson.target_step
            and Lesson.chapter == Lesson.target
            and Lesson.step_i >= Lesson.target_step
        then
            -- Back's target step is reached: teach from here, once the table
            -- has settled.
            Lesson._cur = nil
            local run = Lesson._run
            local function go()
                if Lesson._run ~= run or Lesson.mode ~= "ff" then
                    return
                end
                Lesson.target_step = nil
                Lesson.mode = "teach"
                if ch.on_start then
                    pcall(ch.on_start, Lesson._ctx(ch, nil))
                end
                Lesson.paint()
                Lesson._enter()
            end
            Lesson._await(function()
                return Lesson.H.calm()
            end, go, Lesson.SETTLE_TIMEOUT_S, go)
            return
        end
        local cur = { ch = ch, step = step, elapsed = 0, did = false }
        cur.ctx = Lesson._ctx(ch, step)
        Lesson._cur = cur
        if Lesson.mode == "ff" and step.ff == false then
            Lesson._leave(cur)
            return
        end
        Lesson._open(cur)
    end

    ---Is a decision of the human seat pending that no step of this chapter
    ---from `from_i` on, and no incidental answer, deals with? (skip_if must
    ---not step over it; a chapter must not end on it.)
    function Lesson.human_owes(ch, from_i)
        local d = State.pending_decision
        if type(d) ~= "table" or Lesson.decision_seat(d) ~= Lesson.SEAT then
            return false
        end
        if Lesson._incidental(d) then
            return false
        end
        for i = from_i or 1, #((ch and ch.steps) or {}) do
            local s = ch.steps[i]
            local e = s.expect or {}
            if e.decision == d.type then
                return false
            end
            for _, t in ipairs(s.claims or {}) do
                if Lesson.claim_matches(t, d) then
                    return false
                end
            end
        end
        return true
    end

    ---Open the step: its skip_if (held while the human still owes an answer
    ---the rest of the chapter does not deal with), then paint, point, watch.
    function Lesson._open(cur)
        local step = cur.step
        if step.skip_if then
            local ok, yes = pcall(step.skip_if, cur.ctx)
            if ok and yes then
                if Lesson.human_owes(cur.ch, Lesson.step_i + 1) or not Lesson.H.calm() then
                    -- Held: _tick re-opens it once the prompt is answered
                    -- (the unplanned prompt's safe answer, at worst).
                    cur.held = true
                    return
                end
                cur.held = false
                Lesson._leave(cur)
                return
            end
        end
        cur.held = false
        if step.die ~= nil then
            Lesson._forced[Lesson.SEAT] = Lesson._v(step.die, cur.ctx)
        end
        if step.on_enter then
            pcall(step.on_enter, cur.ctx)
        end
        if Lesson.mode == "teach" then
            Lesson.paint()
            if step.roll_at ~= nil then
                -- A roll: the die comes next to the action, and the view
                -- frames the two units and the die (the result stays framed).
                Lesson.die_to_action(cur)
            elseif step.camera ~= nil then
                Lesson._camera(step.camera, cur.ctx)
            else
                Lesson._auto_camera(cur)
            end
            if step.lock then
                Lesson._lock_pieces(step.movable and Lesson._v(step.movable, cur.ctx) or {})
            end
            Lesson._repoint()
            Lesson._play_voice(Lesson.step_opens_voice(step))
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
        -- A step whose moment has not come (its prompt is not up yet) is
        -- skipped as soon as it comes (_tick), never early.
        if cur.step.when then
            local okw, ready = pcall(cur.step.when, cur.ctx)
            if not (okw and ready) then
                cur.skip_wanted = true
                return true
            end
        end
        cur.skip_wanted = false
        cur.did = true
        cur.confirmed = true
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
        local fast = Lesson.mode ~= "teach" or cur.fast
        local nb = cur.step.watch[(cur.beat or 0) + 1]
        if nb ~= nil and not fast and Lesson.voice_busy() then
            -- S251: the line of the beat before is still being said: the next
            -- beat (its caption, its line, its action) waits for it, so the
            -- narration keeps step with the table. Silent when the voice is
            -- off; never longer than VOICE_WAIT_CAP_S.
            Lesson._await(function()
                return Lesson._cur ~= cur or cur.fast or not Lesson.voice_busy()
            end, function()
                Lesson._run_beat(cur)
            end, Lesson.VOICE_WAIT_CAP_S)
            return
        end
        Lesson._run_beat(cur)
    end

    ---One watched beat: the next of the current step (Lesson._next_beat).
    function Lesson._run_beat(cur)
        if Lesson._cur ~= cur then
            return
        end
        cur.beat = (cur.beat or 0) + 1
        local b = cur.step.watch[cur.beat]
        if b == nil then
            cur.watch_done = true
            Lesson._check()
            Lesson.sync_turn()
            return
        end
        local fast = Lesson.mode ~= "teach" or cur.fast
        cur.ctx.paced = not fast
        if not fast then
            if b.caption then
                Lesson.paint(b.caption)
            end
            Lesson._play_voice(b.voice)
            Lesson._camera(b.camera, cur.ctx)
        end
        Lesson.sync_turn() -- the beat count on the banner
        local timeout = fast and math.max(Lesson.FF_STEP_TIMEOUT_S, b.timeout or 0)
            or (b.timeout or Lesson.BEAT_TIMEOUT_S)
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
        if ch.written and i == Lesson.target and not Lesson.target_step then
            Lesson.mode = "teach"
            if ch.on_start then
                pcall(ch.on_start, Lesson._ctx(ch, nil))
            end
        elseif Lesson.mode ~= "ff" then
            Lesson.mode = "ff"
        end
        if Lesson.mode == "ff" then
            -- The whole table while it is prepared (live 2026-12-14: the view
            -- stayed wherever the last step had left it).
            Lesson._camera(Lesson.H.overview(40, 65))
        end
        Lesson.paint()
        Lesson._enter()
    end

    ---Seconds the end of a chapter waits for the table to settle before it
    ---ends anyway (teaching) or fails (fast-forward).
    Lesson.SETTLE_TIMEOUT_S = 20

    ---May the chapter end now? Nothing in motion, and no prompt of the human
    ---seat pending that the next chapter does not expect.
    function Lesson.settled_for_end(i)
        if not Lesson.H.calm() then
            return false
        end
        local d = State.pending_decision
        if type(d) ~= "table" or Lesson.decision_seat(d) ~= Lesson.SEAT then
            return true
        end
        if Lesson._incidental(d) then
            return true
        end
        local nxt = Lesson.CHAPTERS[(i or Lesson.chapter or 0) + 1]
        for _, t in ipairs((nxt and nxt.expects) or {}) do
            if t == d.type then
                return true
            end
        end
        return false
    end

    ---The last step is done: end the chapter once the table has settled
    ---(a counterattack's damage prompt, a model still gliding...).
    function Lesson._finish_chapter()
        local i = Lesson.chapter
        local run = Lesson._run
        Lesson._cur = nil
        Lesson._await(
            function()
                return Lesson.settled_for_end(i)
            end,
            function()
                if Lesson._run == run and Lesson.chapter == i then
                    Lesson._chapter_done()
                end
            end,
            Lesson.SETTLE_TIMEOUT_S,
            function()
                if Lesson._run ~= run or Lesson.chapter ~= i then
                    return
                end
                if Lesson.mode == "ff" then
                    Lesson._fail("the end of chapter " .. tostring(i) .. " (the table did not settle)")
                    return
                end
                Lesson._say("[Lesson] the table did not settle; going on.", { r = 1, g = 0.7, b = 0.4 })
                Lesson._chapter_done()
            end
        )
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
            Lesson.hud_tag(nil)
            Lesson.paint()
            local done_ch = Lesson.CHAPTERS[i]
            Lesson.show_offer((done_ch and done_ch.final_offer) or "end", i)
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
        Lesson.hud_tag(nil)
        Lesson._say("[Lesson] Could not prepare the table: " .. tostring(where) .. ".", { r = 1, g = 0.5, b = 0.4 })
        Lesson.paint("The table could not be prepared.\nPress Replay chapter to try again.")
    end

    ---Start a lesson at chapter `chapter` (default 0): a new Easy vs-Bot game
    ---through the normal menu chain (Bot.setup_vs_bot, the seeker buttons,
    ---their confirm), then, at Start the Game, chapter 0 taught or a
    ---fast-forward to `chapter`.
    ---@param player userdata|nil the Player who pressed the button
    ---@param chapter integer|nil
    function Lesson.start(player, chapter, step)
        chapter = Lesson.next_written(chapter or 0) or 0
        ---Back: the step of `chapter` to teach from (the steps before it are
        ---played forward by script).
        Lesson.target_step = (type(step) == "number" and step > 1) and step or nil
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
        -- What a reloaded lesson left on the table (its save carried them).
        Lesson._unlock_pieces()
        Lesson.sweep_residue()
        Lesson._offer = nil
        Lesson.show_offer(nil)
        if Bot and Bot.setup_vs_bot then
            pcall(Bot.setup_vs_bot, player, Lesson.BOT_LEVEL, true)
        end
        Lesson._restarting = false
        Lesson._run = (Lesson._run or 0) + 1
        Lesson._reset_run()
        Lesson.last_camera = nil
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
                Lesson.mode = (chapter == 0 and not Lesson.target_step) and "teach" or "ff"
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
        local on_now = State.swift_prompts_on and State.swift_prompts_on(Lesson.SEAT) or false
        -- What the human had before the lesson, recorded once (a resumed
        -- lesson keeps the value its save carried); _teardown restores it,
        -- whatever a chapter switched later (chapter 5 turns them on).
        if Lesson._prompts_initial == nil and State.swift_prompts_on then
            Lesson._prompts_initial = on_now and true or false
        end
        if on_now and UI_Engine and UI_Engine.toggle_swift_prompts then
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
        Lesson.hud_tag(nil)
        local want = Lesson._prompts_initial
        if want == nil and Lesson._prompts_were then
            want = true
        end
        if want ~= nil and State.swift_prompts_on and State.swift_prompts_on(Lesson.SEAT) ~= want then
            if UI_Engine and UI_Engine.toggle_swift_prompts then
                pcall(UI_Engine.toggle_swift_prompts, Lesson.SEAT)
            end
        end
        Lesson._prompts_were = nil
        Lesson._prompts_initial = nil
        Lesson.hud_tag(nil)
        if Lesson._flash then
            Lesson._set(Lesson._flash.id, "outline", Lesson._flash.outline or "#4a4a6a")
            Lesson._flash = nil
        end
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
        -- S251: no banner and no voice outlive the lesson.
        Lesson._voice_stop()
        Lesson._auto_d = nil
        Lesson._turn = "idle"
        Lesson._turn_hid = nil
        Lesson._turn_said = false
        Lesson._turn_due = false
        Lesson.paint_turn(nil, true)
    end

    ---Leave the lesson: everything restored, the panels hidden. The game in
    ---progress goes on against the Easy bot (its hold ends).
    ---@param opts table|nil { new_game = true }: a new game follows (no line)
    function Lesson.stop(opts)
        if not Lesson.on and Lesson._offer == nil then
            return
        end
        Lesson._teardown() -- unlocks a resumed save's locks too
        Lesson._offer = nil
        Lesson.show_panels(false)
        Lesson.show_offer(nil)
        -- The corner picker painted big for the lesson goes back to normal.
        if Lesson.H.pending("deployment_zone_choice") and Setup and Setup.create_deployment_buttons then
            pcall(function()
                local bf = getObjectFromGUID(Config.GUIDS.battlefield)
                if bf then
                    bf.clearButtons()
                    local dbg = rawget(_G, "create_battlefield_debug_buttons")
                    if dbg then
                        dbg()
                    end
                end
                Setup.create_deployment_buttons()
            end)
        end
        local in_game = State.setup_started == true or (State.current_phase ~= nil and State.current_phase ~= "setup")
        if not (opts and opts.new_game) and in_game then
            Lesson._say(Lesson.LEAVE_LINE, { r = 0.95, g = 0.85, b = 0.5 })
        end
    end

    Lesson.LEAVE_LINE = "[Lesson] The game goes on against the Easy bot. "
        .. "Both decks are still in the lesson's order (not shuffled)."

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

    ---One poll tick of `dt` seconds: the step, then the voice slot and the
    ---turn banner (S251).
    function Lesson._tick(dt)
        Lesson._tick_step(dt)
        Lesson._voice_tick(dt)
        Lesson.paint_loading()
        Lesson.sync_turn(true)
    end

    ---The step's part of a poll tick.
    function Lesson._tick_step(dt)
        Lesson._clock = (Lesson._clock or 0) + dt
        Lesson._expire_refused(false)
        local cur = Lesson._cur
        if cur == nil then
            return
        end
        cur.elapsed = (cur.elapsed or 0) + dt
        if cur.held then
            if Lesson.mode == "ff" and cur.elapsed > (cur.step.timeout or Lesson.FF_STEP_TIMEOUT_S) then
                Lesson._fail("step " .. tostring(cur.step.id) .. " of chapter " .. tostring(cur.ch.index))
                return
            end
            Lesson._open(cur)
            return
        end
        if Lesson.mode == "teach" then
            Lesson._sample_pointer()
            Lesson._pulse_tick()
            if cur.skip_wanted then
                Lesson.skip()
            end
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
        -- S251: while the lesson acts for the player (it answers their
        -- prompt, glides a piece) the arrow stays off; sync_turn points
        -- again when the turn comes back.
        if Lesson.turn() == "watch" then
            return
        end
        Lesson._ptr("clear", "point")
        Lesson._ptr("clear", "hud")
        Lesson._ptr("clear", "highlight")
        Lesson._ptr("clear", "drag")
        Lesson.hud_tag(nil)
        if step.highlight then
            -- A glow on one more object (a hand card to drag) beside the point.
            local okh, hg = pcall(Lesson._v, step.highlight, cur.ctx)
            if okh and hg then
                Lesson._ptr("highlight", hg)
            end
        end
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
            local id = Lesson._v(spec.id, ctx)
            Lesson._ptr("hud", id, spec.opts)
            Lesson.hud_tag(id)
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

    ---The HUD panels a pointed button may sit in (a button id maps to its
    ---panel by prefix, Lesson.hud_panel_of).
    Lesson.HUD_TAG_AT = {
        enginePrompt = true,
        engineSkills = true,
        engineSkillBtn = true, -- engineSkillBtn<i> does not start with "engineSkills"
        engineSpellPick = true,
        engineDiscardPick = true,
        engineSwiftReaction = true,
        enginePlayerInfo = true,
    }
    Lesson.HUD_PULSE_COLORS = { "#FFD700", "#FFFFFF" }
    ---The pointed button's colours: two close golds, swapped slowly (owner,
    ---2026-12-15: the gold / white blink was distracting), and the fallback
    ---when its own could not be read.
    Lesson.HUD_BTN_GOLD = { "#E9BE4A|#F6D77E|#C9A443|#E9BE4A88", "#F5D062|#F6D77E|#C9A443|#F5D06288" }
    Lesson.HUD_BTN_PLAIN = "#2d5a27|#3d7a37|#1d4a17|#2d5a2788"
    ---The small arrow at the pointed button (a Text "<id>Arrow" in a zero-size
    ---panel "<id>ArrowHost" just before the button, ui.lua): its two resting offsets, by the side it sits on.
    Lesson.HUD_ARROW_AT = { top = { "38 30", "38 36" }, left = { "-34 -21", "-40 -21" } }

    ---Which side of button `id` its arrow sits on.
    function Lesson.hud_arrow_side(id)
        if string.sub(id, 1, 22) == "engineSwiftReactionBtn" then
            return "left"
        end
        return "top"
    end

    ---The HUD panel an element id belongs to (the longest prefix that names a
    ---panel of HUD_TAG_AT), or nil.
    function Lesson.hud_panel_of(id)
        if type(id) ~= "string" then
            return nil
        end
        local best = nil
        for panel, _ in pairs(Lesson.HUD_TAG_AT) do
            if string.sub(id, 1, #panel) == panel and (best == nil or #panel > #best) then
                best = panel
            end
        end
        return best
    end

    ---Mark HUD button `id` as the one to press: the button itself turns
    ---gold and a small arrow points at it. Nothing else changes (no tag, no
    ---panel outline). nil gives the last marked button its own look back.
    function Lesson.hud_tag(id)
        local panel = Lesson.hud_panel_of(id)
        local wb = Lesson._tag_btn
        if wb and wb.id ~= id then
            Lesson._set(wb.id, "colors", wb.colors or Lesson.HUD_BTN_PLAIN)
            Lesson._set(wb.id, "textColor", wb.text or "#FFFFFF")
            Lesson._set(wb.id .. "ArrowHost", "active", "false")
            Lesson._tag_btn = nil
        end
        if panel ~= nil and id ~= panel and Lesson._tag_btn == nil then
            local colors, text = nil, nil
            pcall(function()
                colors = UI.getAttribute(id, "colors")
                text = UI.getAttribute(id, "textColor")
            end)
            Lesson._tag_btn = { id = id, colors = colors, text = text, phase = 0, side = Lesson.hud_arrow_side(id) }
            Lesson._set(id, "colors", Lesson.HUD_BTN_GOLD[1])
            Lesson._set(id, "textColor", "#141012")
            Lesson._set(id .. "Arrow", "offsetXY", Lesson.HUD_ARROW_AT[Lesson._tag_btn.side][1])
            Lesson._set(id .. "ArrowHost", "active", "true")
        end
    end

    ---The poll's slow pulse: the arrow steps between its two offsets, the
    ---button between two close golds at half that pace; a flashed panel
    ---(Lesson.hud_flash) alternates a few times, then gets its outline back.
    function Lesson._pulse_tick()
        local tb = Lesson._tag_btn
        if tb ~= nil then
            tb.phase = (tb.phase or 0) + 1
            Lesson._set(tb.id .. "Arrow", "offsetXY", Lesson.HUD_ARROW_AT[tb.side][(tb.phase % 2) + 1])
            if tb.phase % 2 == 0 then
                Lesson._set(tb.id, "colors", Lesson.HUD_BTN_GOLD[(math.floor(tb.phase / 2) % 2) + 1])
            end
        end
        local f = Lesson._flash
        if f ~= nil then
            f.left = f.left - 1
            if f.left <= 0 then
                Lesson._set(f.id, "outline", f.outline or "#4a4a6a")
                Lesson._flash = nil
            else
                Lesson._set(f.id, "outline", Lesson.HUD_PULSE_COLORS[(f.left % 2) + 1])
            end
        end
    end

    ---Flash a HUD panel's outline for a few poll ticks (the echo readout when
    ---echo is spent). Not a pointer: nothing to click.
    function Lesson.hud_flash(id)
        if Lesson._flash and Lesson._flash.id ~= id then
            Lesson._set(Lesson._flash.id, "outline", Lesson._flash.outline or "#4a4a6a")
            Lesson._flash = nil
        end
        if Lesson._flash == nil then
            local outline = nil
            pcall(function()
                outline = UI.getAttribute(id, "outline")
            end)
            Lesson._flash = { id = id, outline = outline }
        end
        Lesson._flash.left = 6
        Lesson._set(id, "outline", Lesson.HUD_PULSE_COLORS[1])
    end

    ---Does the framing `old` already show what `new` would frame? The same
    ---direction, `new`'s point well inside `old`'s field, and not much closer
    ---or wider.
    function Lesson.camera_covers(old, new)
        if type(old) ~= "table" or type(new) ~= "table" then
            return false
        end
        local ok, yes = pcall(function()
            local op, np = old.position, new.position
            local od, nd = tonumber(old.distance), tonumber(new.distance)
            if not (op and np and od and nd) then
                return false
            end
            if math.abs((old.yaw or 0) - (new.yaw or 0)) > 10 or math.abs((old.pitch or 0) - (new.pitch or 0)) > 15 then
                return false
            end
            local dx = (op.x or op[1]) - (np.x or np[1])
            local dz = (op.z or op[3]) - (np.z or np[3])
            return math.sqrt(dx * dx + dz * dz) <= 0.25 * od and nd <= od * 1.1 and nd >= od * 0.4
        end)
        return ok and yes or false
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
            -- A view that already shows the new target stays where it is
            -- (owner, 2026-12-15: the view jumped at every step).
            if Lesson.camera_covers(Lesson.last_camera, c) then
                return
            end
            -- The last framing asked for (read by the walkthrough capture driver).
            Lesson.last_camera = c
            pcall(function()
                pl.lookAt(c)
            end)
        end
    end

    -- S251: the voice. TTS has one music player: a new clip REPLACES the one
    -- playing (setCurrentAudioclip), and it cannot say when a clip ends. So a
    -- line is taken to last its words at VOICE_WPS (plus VOICE_PAD_S, plus
    -- the time it spends "Loading", up to VOICE_LOAD_CAP_S), and a line asked
    -- for meanwhile waits in a small queue: at most one turn-state line (watch
    -- / your turn, which drops what was still waiting from the stretch
    -- before) and one step line (a newer step line replaces a waiting one, so
    -- the voice never falls behind the table). The queue moves on the poll
    -- (Lesson._voice_tick). Nothing waits on the voice except a watched beat
    -- (Lesson._next_beat, capped); a step never does.

    ---Is there a voice to play: on, hosted, and a music player?
    function Lesson.voice_active()
        return Lesson.voice == true
            and type(Lesson.AUDIO_BASE) == "string"
            and Lesson.AUDIO_BASE ~= ""
            and rawget(_G, "MusicPlayer") ~= nil
    end

    ---The narration text of voice key `key` (nil when unknown).
    function Lesson.voice_text(key)
        if key == Lesson.VOICE_WATCH.key then
            return Lesson.VOICE_WATCH.say
        elseif key == Lesson.VOICE_TURN.key then
            return Lesson.VOICE_TURN.say
        end
        local ids = {}
        for i, _ in pairs(Lesson.CHAPTERS) do
            ids[#ids + 1] = i
        end
        for _, r in ipairs(Lesson.voice_lines(ids)) do
            if r.key == key then
                return r.text
            end
        end
        for t, note in pairs(Lesson.AUTO_NOTE or {}) do
            if Lesson.auto_voice_key(t) == key then
                return note
            end
        end
        return nil
    end

    ---Seconds line `key` is taken to last.
    function Lesson.voice_secs(key)
        -- The clip's own length where it is known (lua/lessons/voice_len.lua,
        -- written from the clips): the estimate was up to 2.6 s short and up
        -- to 3.5 s long against the real clips, and a short one cuts the line.
        local known = Lesson.VOICE_LEN and Lesson.VOICE_LEN[key]
        if known then
            return known + Lesson.VOICE_PAD_S
        end
        local text = Lesson.voice_text(key)
        if text == nil then
            return 3
        end
        local words = 0
        for _ in string.gmatch(text, "%S+") do
            words = words + 1
        end
        return words / Lesson.VOICE_WPS + Lesson.VOICE_PAD_S
    end

    ---Is a line being said now?
    function Lesson.voice_playing()
        local v = Lesson._vo
        return v ~= nil and ((Lesson._clock or 0) - v.t) < v.secs
    end

    ---Is a line being said, or waiting to be?
    function Lesson.voice_busy()
        return Lesson.voice_playing() or #(Lesson._vo_queue or {}) > 0
    end

    ---Ask for line `key`: said now when nothing is, else queued (see above).
    ---`kind` "state" for the watch / your-turn lines; `defer`: queued even
    ---when nothing is said (the poll starts it). Never throws.
    ---@return boolean
    function Lesson._play_voice(key, kind, defer)
        Lesson._vo_dropped = {}
        if type(key) ~= "string" or not Lesson.voice_active() then
            return false
        end
        Lesson._vo_queue = Lesson._vo_queue or {}
        local q = Lesson._vo_queue
        if not defer and not Lesson.voice_playing() and #q == 0 then
            return Lesson._start_voice(key)
        end
        if kind == "state" then
            Lesson._vo_dropped = Lesson._voice_put_state({ key = key, kind = kind })
            return true
        end
        local last = q[#q]
        if last ~= nil and last.kind ~= "state" then
            q[#q] = { key = key, kind = kind }
        else
            q[#q + 1] = { key = key, kind = kind }
        end
        return true
    end

    ---Queue state line `e`: the state lines still waiting are dropped (and
    ---returned), a waiting step line is kept and goes after it (the
    ---instruction is said after "your turn", never lost to it).
    ---@return table[] dropped
    function Lesson._voice_put_state(e)
        local q = Lesson._vo_queue or {}
        Lesson._vo_queue = q
        local dropped = {}
        for i = #q, 1, -1 do
            if q[i].kind == "state" then
                table.insert(dropped, 1, table.remove(q, i))
            end
        end
        table.insert(q, 1, e)
        return dropped
    end

    ---Take line `key` back out of the queue (not yet started).
    function Lesson._voice_unqueue(key)
        local q = Lesson._vo_queue or {}
        for i = #q, 1, -1 do
            if q[i].key == key then
                table.remove(q, i)
            end
        end
    end

    ---Start clip `key` on the music player (once, not repeated).
    function Lesson._start_voice(key)
        local mp = rawget(_G, "MusicPlayer")
        if mp == nil then
            return false
        end
        local ok = pcall(function()
            -- The menu theme sets repeat_track; a line is said once.
            mp.repeat_track = false
            mp.setCurrentAudioclip({ url = Lesson.AUDIO_BASE .. key .. ".mp3", title = "Lesson: " .. key })
            mp.play()
        end)
        if ok then
            Lesson._vo = { key = key, t = Lesson._clock or 0, secs = Lesson.voice_secs(key), load = 0 }
        else
            Lesson._vo = nil
        end
        return ok
    end

    ---The music player's status, or nil.
    function Lesson._voice_status()
        local mp = rawget(_G, "MusicPlayer")
        if mp == nil then
            return nil
        end
        local ok, st = pcall(function()
            return mp.player_status
        end)
        return ok and st or nil
    end

    ---The poll's part of the voice: a clip still loading has not started
    ---(up to VOICE_LOAD_CAP_S); a line over lets the next one in.
    function Lesson._voice_tick(dt)
        local v = Lesson._vo
        if v ~= nil then
            if (v.load or 0) < Lesson.VOICE_LOAD_CAP_S and Lesson._voice_status() == "Loading" then
                v.load = (v.load or 0) + dt
                v.t = v.t + dt
            end
            if not Lesson.voice_playing() then
                Lesson._vo = nil
            end
        end
        local q = Lesson._vo_queue or {}
        if Lesson._vo == nil and #q > 0 then
            local nxt = table.remove(q, 1) -- q is not empty (MoonSharp)
            if Lesson.voice_active() then
                Lesson._start_voice(nxt.key)
            end
        end
    end

    ---Stop the voice: the line said now (paused) and the queue dropped.
    function Lesson._voice_stop()
        local had = Lesson._vo ~= nil
        Lesson._vo = nil
        Lesson._vo_queue = {}
        local mp = rawget(_G, "MusicPlayer")
        if had and mp ~= nil then
            pcall(function()
                mp.pause()
            end)
        end
    end

    -- =====================================================================
    -- S251: the turn state. Derived from the runner alone, so no chapter can
    -- forget it: "watch" while the lesson plays a part for the player (a
    -- watched step, the table being set up, the lesson answering the
    -- player's own prompt, a piece it glides, a held step, the table
    -- settling between steps), "act" when the player is to do the step,
    -- "idle" with no lesson running.
    -- =====================================================================

    ---Why the turn is what it is: nil (idle), "act", "done" (a confirm
    ---step's task is done: press Next), or a watch reason: "setup" (boot /
    ---fast-forward), "beats" (a watched step), "auto" (the lesson answers the
    ---player's prompt), "busy" (between steps, held, a glide, an early Skip).
    ---@return string|nil
    function Lesson.turn_reason()
        if not Lesson.on then
            return nil
        end
        local m = Lesson.mode
        if m == "boot" or m == "ff" then
            return "setup"
        end
        if m ~= "teach" then
            return nil
        end
        local cur = Lesson._cur
        if cur == nil or cur.held or cur.leaving then
            return "busy"
        end
        -- A watched step is the lesson's until it is left (its watch may be
        -- over while it waits for the table), unless it then asks for input.
        if cur.step.watch and not (cur.watch_done and cur.step.allow) then
            return "beats"
        end
        -- A prompt the lesson was to answer, until a step claims it (it is
        -- then the player's: Lesson._drop_auto).
        local d = Lesson._auto_d
        if d ~= nil and State and State.pending_decision == d and not Lesson._claims(cur, d) then
            return "auto"
        end
        if (Lesson._carrying or 0) > 0 or cur.skip_wanted then
            return "busy"
        end
        if Lesson.done_waiting() then
            return "done"
        end
        return "act"
    end

    ---"watch" | "act" | "idle".
    ---@return string
    function Lesson.turn()
        local why = Lesson.turn_reason()
        if why == nil then
            return "idle"
        elseif why == "act" or why == "done" then
            return "act"
        end
        return "watch"
    end

    ---S251 fix round: where a watched step stands in its run (the watched
    ---steps back to back around it, in its chapter): `k`, the captioned beats
    ---shown so far (at least 1), `n`, the captioned beats of the whole run,
    ---and `follows`: a step the player acts on comes after the run in this
    ---chapter. A beat with no caption shows nothing new, so it is not counted.
    ---@return integer k, integer n, boolean follows
    function Lesson.watch_run(cur)
        local steps = (cur.ch and cur.ch.steps) or { cur.step }
        local i = nil
        for j, s in ipairs(steps) do
            if s == cur.step then
                i = j
            end
        end
        if i == nil then
            steps, i = { cur.step }, 1
        end
        -- A watched step that then asks for input (allow) ends a run.
        local function joins(a, b)
            return a ~= nil and b ~= nil and a.watch ~= nil and b.watch ~= nil and a.allow == nil
        end
        local function captioned(s, upto)
            local c = 0
            for b = 1, math.min(upto, #(s.watch or {})) do
                if s.watch[b].caption ~= nil then
                    c = c + 1
                end
            end
            return c
        end
        local first, last = i, i
        while joins(steps[first - 1], steps[first]) do
            first = first - 1
        end
        while joins(steps[last], steps[last + 1]) do
            last = last + 1
        end
        local n, k = 0, 0
        for j = first, last do
            local s = steps[j]
            n = n + captioned(s, #s.watch)
            if j < i then
                k = k + captioned(s, #s.watch)
            elseif j == i then
                k = k + captioned(s, cur.beat or 0)
            end
        end
        k = math.max(1, math.min(k, n))
        local follows = steps[last].allow ~= nil or steps[last + 1] ~= nil
        return k, n, follows
    end

    ---What the banner shows for reason `why`: { label, text, color,
    ---text_color, outline }, or nil (hidden).
    function Lesson.turn_look(why)
        if why == nil then
            return nil
        end
        local cur = Lesson._cur
        if why == "act" or why == "done" then
            local look = Lesson.TURN_LOOK[why]
            local step = cur and cur.step or {}
            local text = Lesson.ACT_TEXT.plain
            -- Folded to the header the step card (and Next) is hidden: only
            -- the arrow on the table is still there to follow.
            local folded = (Lesson.fold or 0) >= 2
            if why == "done" then
                text = folded and Lesson.ACT_TEXT.folded_done or Lesson.ACT_TEXT.done
            elseif step.confirm == "free" then
                text = folded and Lesson.ACT_TEXT.folded or Lesson.ACT_TEXT.next
            elseif step.point ~= nil or step.drag ~= nil then
                text = Lesson.ACT_TEXT.point
            elseif folded then
                text = Lesson.ACT_TEXT.folded
            end
            return {
                label = "YOUR TURN",
                text = text,
                color = look.color,
                text_color = look.text_color,
                outline = look.outline,
            }
        end
        local look = Lesson.TURN_LOOK.watch
        -- The table being prepared is a wait, not something to watch.
        local label = why == "setup" and "LOADING" or "WATCH"
        local text = Lesson.WATCH_TEXT[why] or Lesson.WATCH_TEXT.busy
        if why == "beats" and cur ~= nil then
            local k, n, follows = Lesson.watch_run(cur)
            if n > 1 then
                label = "WATCH " .. tostring(k) .. " of " .. tostring(n)
            end
            if not follows then
                text = Lesson.WATCH_TEXT.beats_end
            end
        end
        return {
            label = label,
            text = text,
            color = look.color,
            text_color = look.text_color,
            outline = look.outline,
        }
    end

    ---Paint the banner for reason `why` (only when it changed, or `force`).
    function Lesson.paint_turn(why, force)
        local look = Lesson.turn_look(why)
        local sig = look and (look.label .. "|" .. look.text .. "|" .. look.color) or "idle"
        if sig == Lesson._turn_painted and not force then
            return
        end
        Lesson._turn_painted = sig
        -- The panel's layout follows the banner (Lesson.paint_fold).
        local was_shown = Lesson._turn_shown == true
        Lesson._turn_shown = look ~= nil
        if look == nil then
            Lesson._set("engineLessonTurn", "active", "false")
            if was_shown then
                Lesson.paint_fold()
            end
            return
        end
        Lesson._set("engineLessonTurn", "color", look.color)
        Lesson._set("engineLessonTurnLabel", "text", look.label)
        Lesson._set("engineLessonTurnLabel", "color", look.text_color)
        Lesson._set("engineLessonTurnText", "text", look.text)
        Lesson._set("engineLessonTurnText", "color", look.text_color)
        Lesson._set("engineLessonCaption", "outline", look.outline)
        Lesson._set("engineLessonTurn", "active", "true")
        if not was_shown then
            Lesson.paint_fold()
        end
    end

    ---Say the watch line for this stretch (once).
    function Lesson._announce_watch(why)
        Lesson._turn_said = true
        local d = Lesson._auto_d
        if why == "auto" and d ~= nil then
            Lesson._play_voice(Lesson.auto_voice_key(Lesson.AUTO_NOTE[d.type] and d.type or "default"), "state")
        elseif Lesson.VOICE_CUES then
            Lesson._play_voice(Lesson.VOICE_WATCH.key, "state")
        end
    end

    ---Bring the banner, the pointer and the voice in line with the turn.
    ---Called on every paint, every engine event and every poll tick
    ---(`from_tick`). On a change to "watch" the arrow goes (the player has
    ---nothing to do) and the watch line is said (at once for a watched step,
    ---the set-up or an answer given for the player; after WATCH_SAY_AFTER_S
    ---for the rest, so a hand-over inside one call says nothing). Back to
    ---"act" after a stretch that was said: the arrow returns at once; the
    ---pulse and "your turn" come on the next poll tick, and are taken back if
    ---the watch resumes first (an answer the lesson gives, then the engine's
    ---next prompt for it, inside one call: one stretch, said once).
    ---@param from_tick boolean|nil
    ---@return string turn
    function Lesson.sync_turn(from_tick)
        local why = Lesson.turn_reason()
        local turn = (why == nil) and "idle" or ((why == "act" or why == "done") and "act" or "watch")
        local was = Lesson._turn or "idle"
        local cur = Lesson._cur
        if turn ~= was then
            Lesson._turn = turn
            Lesson._turn_t = Lesson._clock or 0
            if turn == "watch" then
                if Lesson._turn_due then
                    -- The hand-back did not last to a tick: the same stretch.
                    Lesson._turn_due = false
                    Lesson._voice_unqueue(Lesson.VOICE_TURN.key)
                    -- A watch line it pushed out (still waiting) is put back.
                    local back = Lesson._turn_pushed or {}
                    Lesson._turn_pushed = nil
                    if #back > 0 then
                        Lesson._voice_put_state(back[#back])
                    end
                else
                    Lesson._turn_said = false
                    if why == "setup" or why == "beats" or why == "auto" then
                        Lesson._announce_watch(why)
                    end
                end
                if cur ~= nil and Lesson.mode == "teach" and why ~= "beats" then
                    Lesson._ptr("clear", "point")
                    Lesson._ptr("clear", "drag")
                    Lesson._ptr("clear", "highlight")
                    Lesson._ptr("clear", "hud")
                    Lesson.hud_tag(nil)
                    Lesson._turn_hid = cur
                end
                Lesson.paint_input(cur and Lesson.mode == "teach" and "watch" or nil)
            elseif turn == "act" then
                if was == "watch" then
                    if Lesson._turn_hid ~= nil and Lesson._turn_hid == cur then
                        Lesson._turn_hid = nil
                        Lesson._repoint()
                    end
                    if Lesson._turn_said then
                        -- Queued now (ahead of the step's own line), started
                        -- by the poll: taken back if the watch resumes first.
                        Lesson._turn_due = true
                        if Lesson.VOICE_CUES then
                            Lesson._play_voice(Lesson.VOICE_TURN.key, "state", true)
                            Lesson._turn_pushed = Lesson._vo_dropped
                        else
                            Lesson._turn_pushed = nil
                        end
                    end
                    Lesson.paint_input(cur and Lesson.input_of(cur) or nil)
                end
                Lesson._turn_hid = nil
            else
                Lesson._turn_hid = nil
                Lesson._turn_said = false
                Lesson._turn_due = false
            end
        end
        if turn == "act" and Lesson._turn_due and from_tick then
            Lesson._turn_due = false
            Lesson._turn_pushed = nil
            Lesson._turn_said = false
            Lesson._ptr("pulse")
        elseif
            turn == "watch"
            and not Lesson._turn_said
            and ((Lesson._clock or 0) - (Lesson._turn_t or 0)) >= Lesson.WATCH_SAY_AFTER_S
        then
            Lesson._announce_watch(why)
        end
        Lesson.paint_turn(why)
        return turn
    end

    -- =====================================================================
    -- Panels (XML in ui.lua: engineLessonCaption, engineLessonPanel,
    -- engineLessonOffer)
    -- =====================================================================

    Lesson.MAX_LIST_STEPS = 8
    Lesson.GOLD = "#F0C85A"
    Lesson.GREEN = "#7FD88A"

    function Lesson.show_panels(on)
        Lesson._set("engineLessonPanel", "active", on and "true" or "false")
        if on then
            Lesson.paint_fold()
        else
            Lesson._set("engineLessonInput", "active", "false")
            Lesson.note(nil)
        end
    end

    -- The loading bar (owner, 2026-12-16: a jump to chapter 4 looked frozen).
    -- A jump to a chapter plays the chapters before it by script: measured
    -- at about 45 s for chapter 4 with only "Preparing the table" on screen.
    -- The bar counts the scripted steps done of those to play.

    ---Width of the bar's track (ui.lua, engineLessonLoad).
    Lesson.LOAD_BAR_W = 264
    ---The share of the bar the start takes (decks laid out) before step 1,
    ---and how long that was measured to take.
    Lesson.LOAD_BOOT_SHARE = 0.2
    Lesson.LOAD_BOOT_S = 9
    ---Seconds one unit of step weight is taken to last: a step still running
    ---creeps the bar toward the next step at that pace.
    Lesson.LOAD_UNIT_S = 1
    ---A watched step's weight (it waits for the opponent's scripted moves).
    Lesson.LOAD_WATCH_WEIGHT = 4

    ---How much of the bar a scripted step takes: `load_weight` when the step
    ---sets one (a long one: chapter 2's round 1), else by its kind.
    function Lesson.load_weight(step)
        if type(step) ~= "table" then
            return 0
        end
        if type(step.load_weight) == "number" then
            return step.load_weight
        end
        return step.watch and Lesson.LOAD_WATCH_WEIGHT or 1
    end

    ---How far the table preparation is, 0..1; nil when nothing is being
    ---prepared (not boot / fast-forward).
    ---@return number|nil
    function Lesson.load_fraction()
        local m = Lesson.mode
        if not Lesson.on or (m ~= "boot" and m ~= "ff") then
            return nil
        end
        local boot = Lesson.LOAD_BOOT_SHARE
        if m == "boot" then
            -- The clock runs while the decks are laid out: creep to the share.
            return boot * math.min(1, (Lesson._clock or 0) / Lesson.LOAD_BOOT_S)
        end
        local target = Lesson.target or 0
        local total, done, running = 0, 0, 0
        for i = 0, target do
            local ch = Lesson.CHAPTERS[i]
            local steps = ch and ch.steps or {}
            local n = #steps
            if i == target then
                n = math.min(n, math.max(0, (Lesson.target_step or 1) - 1))
            end
            for k = 1, n do
                local w = Lesson.load_weight(steps[k])
                total = total + w
                if i < (Lesson.chapter or 0) or (i == Lesson.chapter and k < (Lesson.step_i or 1)) then
                    done = done + w
                elseif i == Lesson.chapter and k == Lesson.step_i then
                    running = w
                end
            end
        end
        if total <= 0 then
            return 1
        end
        local cur = Lesson._cur
        local creep = 0
        if cur and running > 0 then
            creep = running * math.min(0.9, (cur.elapsed or 0) / (running * Lesson.LOAD_UNIT_S))
        end
        return boot + (1 - boot) * math.min(1, (done + creep) / total)
    end

    ---Show the loading bar at the current fraction, or hide it. It never
    ---moves back within one preparation.
    function Lesson.paint_loading()
        local f = Lesson.load_fraction()
        if f == nil then
            if Lesson._load_pct ~= nil then
                Lesson._load_pct = nil
                Lesson._set("engineLessonLoad", "active", "false")
            end
            return
        end
        local pct = math.floor(math.max(0, math.min(1, f)) * 100 + 0.5)
        local was = Lesson._load_pct
        if was ~= nil and pct <= was then
            return
        end
        Lesson._load_pct = pct
        Lesson._set("engineLessonLoadFill", "width", tostring(math.max(2, math.floor(Lesson.LOAD_BAR_W * pct / 100))))
        Lesson._set("engineLessonLoadText", "text", "Loading: " .. tostring(pct) .. "%")
        if was == nil then
            Lesson._set("engineLessonLoad", "active", "true")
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
            body = (cur.shown_done and cur.step.done_caption) or cur.step.caption or ""
        elseif Lesson.mode == "end" then
            title = "Lesson complete"
            local done_ch = Lesson.CHAPTERS[Lesson.chapter or -1]
            body = (done_ch and done_ch.end_text)
                or "That is all the lessons written so far.\nPlay on, or replay a chapter."
        end
        if text then
            body = text
        end
        -- The caption column is narrow: the text wraps by itself.
        body = string.gsub(body, "\n", " ")
        Lesson._set("engineLessonCaptionTitle", "text", title)
        Lesson._set("engineLessonCaptionBody", "text", body)
        Lesson.paint_input(cur and Lesson.mode == "teach" and Lesson.input_of(cur) or nil)
        Lesson.paint_next()
        Lesson.paint_list()
        Lesson.paint_loading()
        Lesson.sync_turn()
    end

    ---Is the current step's task done and waiting for Next (the green state)?
    function Lesson.done_waiting()
        local cur = Lesson._cur
        return cur ~= nil and Lesson.mode == "teach" and cur.shown_done == true and cur.has_task == true
    end

    ---The Next button (only on a `confirm` step), the title's colour (gold;
    ---green once the task is done) and Back.
    function Lesson.paint_next()
        local cur = Lesson._cur
        local c = cur and Lesson.mode == "teach" and cur.step.confirm or nil
        local green = Lesson.done_waiting()
        local show = c == "free" or (c == "after" and cur.shown_done == true)
        Lesson._set("engineLessonNextBtn", "active", show and "true" or "false")
        Lesson._set(
            "engineLessonNextBtn",
            "colors",
            green and "#7FD88A|#A5E8AD|#5CB868|#7FD88A88" or "#F0C85A|#F6D77E|#C9A443|#F0C85A88"
        )
        local hue = green and Lesson.GREEN or Lesson.GOLD
        Lesson._set("engineLessonCaptionTitle", "color", hue)
        -- S251: the step card's frame is blue while the lesson plays a part.
        local watching = Lesson.turn() == "watch"
        Lesson._set("engineLessonCaption", "outline", watching and Lesson.TURN_LOOK.watch.outline or hue)
        local can_back = Lesson.mode == "end" or (Lesson.mode == "teach" and cur ~= nil)
        if can_back and Lesson.chapter == 0 and Lesson.mode == "teach" and Lesson.step_i <= 1 then
            can_back = false
        end
        -- Shown or hidden, never greyed: a button switched back to interactable
        -- kept its disabled look (live 2026-12-15).
        Lesson._set("engineLessonBackBtn", "active", can_back and "true" or "false")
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
        if Lesson.turn() == "watch" then
            return "watch" -- S251: the lesson acts for the player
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
        rdrag = "TURN",
        wheel = "WHEEL",
        hover = "LOOK",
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
            -- A card in a hand is on screen wherever the view is (the hand
            -- strip): the view frames only where it goes. Framing the hand
            -- itself swung the view far behind the table (live 2026-12-15).
            local in_hand = false
            pcall(function()
                for _, pl in ipairs(Player.getPlayers()) do
                    for _, o in ipairs(pl.getHandObjects()) do
                        if o.getGUID() == pg then
                            in_hand = true
                        end
                    end
                end
            end)
            if in_hand and to then
                x, z = to[1], to[2]
            else
                pcall(function()
                    local p = getObjectFromGUID(pg).getPosition()
                    x, z = p.x, p.z
                end)
            end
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

    ---The step list of the current chapter, a window of MAX_LIST_STEPS rows
    ---round the current step: { text, colour } each. Done steps are green,
    ---the current one gold (green once its task is done), the rest grey.
    ---@return table[]
    function Lesson.list_rows()
        if Lesson.mode == "boot" or Lesson.mode == "ff" then
            return { { "Preparing the table...", "#B8B0A4" } }
        end
        local i = (Lesson.mode == "teach" or Lesson.mode == "end") and Lesson.chapter or Lesson.target
        local ch = i and Lesson.CHAPTERS[i]
        if ch == nil then
            return {}
        end
        local done = Lesson._done[i] or {}
        local all = {}
        local at = 1
        local cur = Lesson._cur
        for _, s in ipairs(ch.steps) do
            if s.ff ~= false or ch.written then
                local name = tostring(s.title or s.id)
                if cur and cur.step == s then
                    at = #all + 1
                    all[#all + 1] = { ">  " .. name, Lesson.done_waiting() and Lesson.GREEN or Lesson.GOLD }
                elseif done[s.id] then
                    all[#all + 1] = { "+  " .. name, "#6FB87A" }
                else
                    all[#all + 1] = { "    " .. name, "#B8B0A4" }
                end
            end
        end
        local max = Lesson.MAX_LIST_STEPS
        local first = 1
        if #all > max then
            first = math.max(1, math.min(at - 3, #all - max + 1))
        end
        local rows = {}
        for k = first, math.min(#all, first + max - 1) do
            rows[#rows + 1] = all[k]
        end
        return rows
    end

    ---The list as plain text (one row per line).
    ---@return string
    function Lesson.list_text()
        local lines = {}
        for _, r in ipairs(Lesson.list_rows()) do
            lines[#lines + 1] = r[1]
        end
        return table.concat(lines, "\n")
    end

    function Lesson.paint_list()
        local i = Lesson.chapter or Lesson.target
        if Lesson.mode == "boot" or Lesson.mode == "ff" then
            i = Lesson.target or i
        end
        Lesson._set(
            "engineLessonChapterTitle",
            "text",
            tostring(i or 0) .. ": " .. tostring(Lesson.CHAPTER_TITLES[i or 0] or "")
        )
        local rows = Lesson.list_rows()
        for k = 1, Lesson.MAX_LIST_STEPS do
            local r = rows[k]
            Lesson._set("engineLessonStep" .. k, "text", r and r[1] or "")
            Lesson._set("engineLessonStep" .. k, "color", r and r[2] or "#B8B0A4")
        end
        for k = 0, Lesson.LAST_CHAPTER do
            local ch = Lesson.CHAPTERS[k]
            local written = ch ~= nil and ch.written == true
            local here = written and k == i
            Lesson._set("engineLessonCh" .. k, "textColor", here and "#141012" or (written and "#D8D0C0" or "#6E6668"))
            Lesson._set(
                "engineLessonCh" .. k,
                "colors",
                here and "#F0C85A|#F6D77E|#C9A443|#F0C85A88" or "#2A262C|#4A444E|#37323A|#2A262C88"
            )
        end
        Lesson._set("engineLessonVoiceBtn", "text", Lesson.voice and "Voice: on" or "Voice: off")
    end

    ---The panel's three sizes: all of it, the current step only, the header.
    ---S251: the turn banner (shown folded too) takes 38 px under the header
    ---while it is shown; hidden (no lesson running, its end, a failed
    ---table) the step card and the list move up into its place (the XML in
    ---ui.lua is the layout with the banner).
    Lesson.fold = 0
    Lesson.TURN_STRIP = 38
    function Lesson.paint_fold()
        local f = Lesson.fold or 0
        local strip = Lesson._turn_shown and Lesson.TURN_STRIP or 0
        Lesson.list_open = f == 0
        Lesson._set("engineLessonBody", "active", f == 0 and "true" or "false")
        Lesson._set("engineLessonCaption", "active", f <= 1 and "true" or "false")
        Lesson._set("engineLessonCaption", "offsetXY", "8 " .. tostring(-36 - strip))
        Lesson._set("engineLessonBody", "offsetXY", "0 " .. tostring(-240 - strip))
        local h = f == 0 and 470 or (f == 1 and 240 or 36)
        Lesson._set("engineLessonPanel", "height", tostring(h + strip))
        Lesson._set("engineLessonFoldBtn", "text", f == 2 and "Show" or "Fold")
        -- The banner's own text follows the fold (Lesson.turn_look).
        if Lesson._turn_shown then
            Lesson.paint_turn(Lesson.turn_reason())
        end
    end

    ---The offer panel: "end" (chapter done: Play on / Replay), "resume" (after
    ---a reload: Continue chapter N / Play on), nil hides it.
    function Lesson.show_offer(kind, chapter)
        Lesson._offer_kind = kind
        Lesson._offer_painted = (kind ~= nil)
        if kind == nil then
            Lesson._set("engineLessonOffer", "active", "false")
            return
        end
        local text, b1
        local b2 = "Play on"
        -- Round C: an offer kind a chapter defines (Lesson.OFFERS, e.g.
        -- chapter 7's "final"): its own text and both button labels.
        local custom = Lesson.OFFERS and Lesson.OFFERS[kind]
        if custom then
            text, b1, b2 = custom.text, custom.b1, custom.b2 or b2
        elseif kind == "resume" then
            text = "You were in lesson chapter " .. tostring(chapter) .. ". Continue it?"
            b1 = "Continue chapter " .. tostring(chapter)
        else
            text = "Chapter " .. tostring(chapter) .. " is done. Play on against the Easy bot, or replay it."
            b1 = "Replay chapter"
        end
        Lesson._set("engineLessonOfferText", "text", text)
        Lesson._set("engineLessonOfferBtn1", "text", b1)
        Lesson._set("engineLessonOfferBtn2", "text", b2)
        Lesson._set("engineLessonOffer", "active", "true")
    end

    -- =====================================================================
    -- Persistence: the chapter index rides in the save (main.lua onSave)
    -- =====================================================================

    ---@return table|nil
    function Lesson.save_fields()
        local rec = nil
        if Lesson.on and (Lesson.chapter or Lesson.target) then
            rec = { chapter = (Lesson.mode == "teach") and Lesson.chapter or Lesson.target }
        elseif Lesson._offer ~= nil then
            rec = { chapter = Lesson._offer }
        end
        if rec == nil then
            return nil
        end
        -- What a reload must still undo on Leave / Play on (fix round): the
        -- human's reaction setting, the locked pieces, the objects the
        -- pointer drew on (TTS saves their lines; the pointer's state dies).
        if Lesson._prompts_initial ~= nil then
            rec.prompts_initial = Lesson._prompts_initial
        end
        if Lesson._prompts_were then
            rec.prompts_were = true
        end
        if next(Lesson._locked or {}) ~= nil then
            rec.locked = {}
            for g, was in pairs(Lesson._locked) do
                rec.locked[g] = was
            end
        end
        local hosts = {}
        for g, lines in pairs(Lesson._saved_hosts or {}) do
            hosts[g] = lines
        end
        for g, lines in pairs(Lesson._ptr("host_record") or {}) do
            hosts[g] = lines
        end
        if next(hosts) ~= nil then
            rec.hosts = hosts
        end
        return rec
    end

    ---A reloaded save that was in a lesson: offer to continue it (a restart and
    ---a fast-forward to that chapter). Only recorded here: onLoad runs this
    ---before the engine XML goes in, so the offer is painted (and the bot held)
    ---by repaint_after_load, a few frames later.
    function Lesson.after_load(rec)
        if type(rec) ~= "table" or type(rec.chapter) ~= "number" then
            return false
        end
        Lesson._offer = rec.chapter
        Lesson._offer_painted = false
        if type(rec.prompts_initial) == "boolean" then
            Lesson._prompts_initial = rec.prompts_initial
        end
        if rec.prompts_were == true then
            Lesson._prompts_were = true
        end
        for g, was in pairs(type(rec.locked) == "table" and rec.locked or {}) do
            if type(g) == "string" then
                Lesson._locked[g] = (was ~= false)
            end
        end
        Lesson._saved_hosts = type(rec.hosts) == "table" and rec.hosts or nil
        return true
    end

    ---Destroy the pointer's leftover pops and give the objects it drew on their
    ---own lines back (a reload keeps both; the pointer's memory of them is gone).
    function Lesson.sweep_residue()
        Lesson._ptr("sweep_pops")
        if Lesson._saved_hosts then
            Lesson._ptr("restore_hosts", Lesson._saved_hosts)
            Lesson._saved_hosts = nil
        end
    end

    ---onLoad's deferred call, once the engine XML is in: the residue swept and
    ---the "continue the lesson?" offer painted (from then on the bot holds).
    function Lesson.repaint_after_load()
        if Lesson.on then
            return
        end
        Lesson.sweep_residue()
        Lesson.paint_turn(nil, true) -- S251: no WATCH / YOUR TURN banner left on
        if Lesson._offer ~= nil then
            Lesson.show_offer("resume", Lesson._offer)
        end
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
            Lesson._voice_stop()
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
        Lesson.fold = ((Lesson.fold or 0) + 1) % 3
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
        local custom = Lesson.OFFERS and Lesson.OFFERS[kind]
        if custom and custom.on then
            custom.on(btn) -- round C: a chapter-defined offer
            return
        end
        if btn == 1 then
            local i = (kind == "resume") and offer or (Lesson.chapter or 0)
            Lesson._offer = nil
            Lesson.start_chapter(i)
            return
        end
        -- Play on: the lesson ends, the game goes on against the Easy bot.
        -- (stop clears the offer itself: cleared first, a reloaded offer --
        -- the lesson not on -- made stop return before restoring anything.)
        Lesson.stop()
    end
end

-- XmlUI / TTS globals (the start handler, setupLessons, is in setup_compat.lua).
-- Each takes a click from the lesson's human seat only: a coloured click of
-- another seat (a spectator, the other player online) changes nothing. A
-- click with no colour (a script, the bridge) passes, as
-- UI_Engine.manual_click_allowed and _prompt_owner_ok do.

---@param player any a Player (userdata in TTS: no type() test), a colour
---  string, or nil
---@return boolean
function Lesson.click_ok(player)
    local colour = nil
    if type(player) == "string" then
        colour = player
    else
        pcall(function()
            colour = player and player.color
        end)
    end
    if colour == nil or colour == "" then
        return true
    end
    return colour == Lesson.human_color()
end

function onLessonSkip(player)
    if Lesson.click_ok(player) then
        Lesson.on_skip()
    end
end
function onLessonNext(player)
    if Lesson.click_ok(player) then
        Lesson.next()
    end
end
function onLessonBack(player)
    if Lesson.click_ok(player) then
        Lesson.back()
    end
end
function onLessonReplay(player)
    if Lesson.click_ok(player) then
        Lesson.on_replay()
    end
end
function onLessonVoice(player)
    if Lesson.click_ok(player) then
        Lesson.on_voice()
    end
end
function onLessonFold(player)
    if Lesson.click_ok(player) then
        Lesson.on_fold()
    end
end
function onLessonExit(player)
    if Lesson.click_ok(player) then
        Lesson.stop()
    end
end
function onLessonOffer1(player)
    if Lesson.click_ok(player) then
        Lesson.on_offer(1)
    end
end
function onLessonOffer2(player)
    if Lesson.click_ok(player) then
        Lesson.on_offer(2)
    end
end
for k = 0, Lesson.LAST_CHAPTER do
    _G["onLessonCh" .. k] = function(player)
        if Lesson.click_ok(player) then
            Lesson.on_chapter(k)
        end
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
