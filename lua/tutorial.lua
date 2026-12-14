-- Tutorial: a guided first game (S99, owner's backlog item 6).
--
-- "Tutorial" on the engine's menu starts an ordinary Clash against the Easy
-- bot with fixed seekers, and keeps a tips panel on screen. The panel always
-- explains the prompt the player is looking at right now: what the step is,
-- and what to do with the mouse to answer it. The player does every step
-- themselves; nothing is played for them (the bot plays its own seat).
--
-- It is a COACH, not a script: the lesson is chosen from the live game state
-- (the pending decision, the placement stage, the result), so it cannot fall
-- out of step with the game, and it needs no state of its own in the save.
--
-- Session memory only. `Tutorial.on` is not saved: a game restored from a
-- save plays on without the panel (stated limit).
--
-- Voice. Each lesson may have a narration clip (Tutorial.AUDIO: key -> URL).
-- TTS plays audio from a URL only, so the table ships empty until the clips
-- are hosted; with a URL present the clip plays the first time its lesson
-- comes up (MusicPlayer).

Tutorial = Tutorial or {}

Tutorial.on = false
Tutorial.seen = {}
Tutorial.current = nil
Tutorial.voice = true

-- The seat the player holds (the vs-Bot start seats the human at Red).
Tutorial.SEAT = "player1"
Tutorial.SEEKERS = { red = "sigrith", blue = "auric" }
Tutorial.TICK_S = 0.4
Tutorial.PANEL = "engineTutorialPanel"

---Narration clips, lesson key -> URL. Empty until the clips are hosted.
Tutorial.AUDIO = {}

---Where the clips are hosted: when set, lesson `key` plays
---AUDIO_BASE .. key .. ".mp3" unless Tutorial.AUDIO names another URL for it.
---The clips are made by scripts/tutorial_voice.py, one <key>.mp3 per lesson.
---Empty = no voice (text only).
---S102 (owner, 2026-11-15): hosted in the owner's public repository made for
---them (the engine's own repository is private, and TTS downloads a clip
---with no login). Heard live: MusicPlayer reported "Play", loaded, on
---roll.mp3 from this address.
Tutorial.AUDIO_BASE = "https://raw.githubusercontent.com/rafaljanwojcik/malediction-tutorial-voice/main/"

---The clip URL for a lesson, or nil.
---@param key string
---@return string|nil
function Tutorial.audio_url(key)
    local url = Tutorial.AUDIO[key]
    if type(url) == "string" and url ~= "" then
        return url
    end
    local base = Tutorial.AUDIO_BASE
    if type(base) == "string" and base ~= "" and Tutorial.LESSONS[key] then
        return base .. key .. ".mp3"
    end
    return nil
end

---S136: clip lengths in seconds (file size / bitrate of the hosted mp3s; made
---by scripts/tutorial_voice.py). A lesson's clip is held for this long: see
---Tutorial.refresh.
Tutorial.DURATION = {
    actions = 35.4,
    activate = 11.4,
    attack_roll = 12.0,
    bid = 24.3,
    bid_choice = 14.7,
    bot = 14.7,
    bot_placing = 10.1,
    charge = 8.0,
    claim_order = 21.2,
    deploy = 26.4,
    deploy_order = 9.8,
    deploy_place = 22.0,
    effect = 12.8,
    equip = 11.9,
    first = 11.4,
    granted = 12.0,
    husks = 25.9,
    initiative = 25.8,
    mulligan = 20.9,
    over = 13.2,
    push = 12.6,
    relic = 14.5,
    relic_use = 10.3,
    retaliation = 19.3,
    roll = 20.9,
    skill = 11.5,
    spell = 12.6,
    start = 16.3,
    swift = 13.4,
    terrain = 28.0,
    welcome = 14.9,
    zone = 10.3,
}
---Added to a clip's length (the download and the start are not instant).
Tutorial.HOLD_MARGIN_S = 1.0
---A clip that is still "Loading" after this long is given up on.
Tutorial.LOAD_CAP_S = 12
---Lessons the player only WATCHES. Nothing the player does ends them, so
---their clip always plays out and the bot waits for it. Every other lesson is
---about the player's own step and ends when the player has done it.
Tutorial.WATCHED = { welcome = true, bot = true, bot_placing = true, over = true }
---Refresh ticks left of the current clip (0 = nothing is being said).
Tutorial._hold = 0
Tutorial._loading = 0

---The lessons. `title` and `body` are what the panel shows. Plain ASCII: the
---text is written into XmlUI attributes.
Tutorial.LESSONS = {
    welcome = {
        title = "Welcome",
        body = "This is a guided game of Clash against the Easy bot. You play Red, with Sigrith Andravos. "
            .. "This panel always explains the step in front of you. You make every move yourself.\n\n"
            .. "The decks are being laid out now.",
    },
    start = {
        title = "Start the game",
        body = "Your deck, seeker and legacy are on your side of the table, and the bot's on the far side.\n\n"
            .. "The yellow box at the top right is the prompt: it always says what the game is waiting for. "
            .. "Press its Start button.",
    },
    roll = {
        title = "Roll your die",
        body = "Dice are real dice. Your red d20 lies near your edge of the board. Hover the mouse over it and press R "
            .. "(or right-click it and choose Roll). The engine reads the result.\n\n"
            .. "This roll decides who places terrain first, or breaks a tie.",
    },
    terrain = {
        title = "Place terrain",
        body = "You and the bot take turns placing terrain, largest piece first, four pieces each. "
            .. "Your pieces are in the tray on your side.\n\n"
            .. "Pick one up and carry it over the board. Rings show where it may not go: terrain stays 3 inches "
            .. "from other terrain and out of the deployment zones. Drop it, then press Confirm in the prompt. "
            .. "If the spot is not allowed, the piece goes back and the chat says why.",
    },
    husks = {
        title = "Place husks",
        body = "Husks hold the relics. At the end of a round a unit within 1 inch of a husk claims a relic from it, "
            .. "worth 10 mastery, if the unit is not engaged and no enemy is next to that husk.\n\n"
            .. "Drag a husk from the tray onto the board, outside the deployment zones and the rings (husks stand "
            .. "at least 10 inches apart), then press Confirm.",
    },
    bot_placing = {
        title = "The bot is placing",
        body = "The bot carries its own piece onto the board. Watch where it goes: terrain blocks movement and sight, "
            .. "and husks are worth fighting over.",
    },
    mulligan = {
        title = "Your opening hand",
        body = "Your hand is the row of cards at the bottom of the screen: units, items, and two kinds of spell "
            .. "(channels and swifts). Hold Alt over a card to read it.\n\n"
            .. "Keep the hand, or take a mulligan: it is shuffled back and you draw one card fewer.",
    },
    bid = {
        title = "The setup bid",
        body = "Each player bids one card from the hand, face down. Both are revealed together, and the higher echo "
            .. "cost wins: that player takes either a deployment zone or the initiative for round 1. "
            .. "Both bid cards are banished.\n\n"
            .. "Drag one card from your hand onto the table to bid it. A cheap card you can spare is a fine bid.",
    },
    bid_choice = {
        title = "You won the bid",
        body = "Choose what you take: your deployment zone, or the initiative for round 1 (the initiative player "
            .. "decides who deploys and who activates first). The other player gets what remains.",
    },
    zone = {
        title = "Choose a deployment zone",
        body = "Click one of the zone buttons at the corners of the board. Your units start inside that zone, "
            .. "so look at where the husks and the terrain are.",
    },
    deploy_order = {
        title = "Who deploys first",
        body = "Choose whether you deploy your units first or second. Deploying second lets you see where the "
            .. "enemy stands.",
    },
    deploy = {
        title = "Deploy your units",
        body = "Units and items cost echo, shown at the top right as your Echo. You gain more every round.\n\n"
            .. "Drag a unit card from your hand onto the table to stage it, as many as you can pay for. "
            .. "Your seeker's card lies beside your deck and is played the same way. An item card is dragged out "
            .. "the same way and then given to a unit. The prompt has a button to finish when you have staged "
            .. "what you want.",
    },
    deploy_place = {
        title = "Place the unit",
        body = "Drag the unit's model into your deployment zone, the marked quarter circle at your corner, anywhere "
            .. "it has room, and press Confirm Placement.\n\n"
            .. "From round 2 a new unit arrives as a reinforcement instead: within 1 inch of one of your units "
            .. "that is not engaged. A green ring marks where.",
    },
    equip = {
        title = "Equip an item",
        body = "Click the Target button on the unit that should carry the item, then confirm. "
            .. "The item's card slides under that unit's card on your side of the table.",
    },
    first = {
        title = "First activation",
        body = "The round begins. Players take turns activating one unit at a time until every unit has acted.\n\n"
            .. "Choose who activates first.",
    },
    activate = {
        title = "Activate a unit",
        body = "It is your turn. Click the Activate button above one of your units. "
            .. "Each unit acts once a round and has 2 action points (AP).",
    },
    actions = {
        title = "Spend the action points",
        body = "Move: pick the unit up. A line shows its route: green fits its speed, red does not. Drop it to walk.\n"
            .. "Attack: click Target on an enemy in reach, then roll your die.\n"
            .. "Charge: press Charge. Enemies it can reach (up to twice its speed) get a green button: click one, "
            .. "then Confirm. It runs in and attacks.\n"
            .. "Spell: drag a channel card from your hand onto the table.\n"
            .. "Skills and Relics open lists on the prompt. Press End Activation when you are done.",
    },
    charge = {
        title = "Charge: pick the target",
        body = "More than one enemy is in reach of this charge. Click Target on the one you want to hit.",
    },
    attack_roll = {
        title = "Roll to hit",
        body = "Hover over your red d20 and press R. The roll plus your unit's Accuracy must reach the target's "
            .. "Defense. The chat shows the sum, and the health bars update.",
    },
    retaliation = {
        title = "Strike back",
        body = "An enemy next to your unit did something that lets your unit strike first: it moved away, shot, "
            .. "or used a skill that provokes. Your unit may retaliate with a free attack before that happens. "
            .. "Retaliate unless you have a reason not to.",
    },
    swift = {
        title = "A swift spell",
        body = "A swift is a spell you may play at the moment its text allows, even on the bot's turn. "
            .. "The prompt lists the swifts you can play now. Play one, or pass.",
    },
    push = {
        title = "Push or pull",
        body = "This attack moves its target. Choose how many inches. Pushing an enemy away from a husk, "
            .. "or into reach of your other units, is often worth more than the damage.",
    },
    spell = {
        title = "Cast the spell",
        body = "The prompt asks what the spell needs: usually a target. Click the purple Target button on a unit, "
            .. "or answer with the prompt's buttons. Spells cost echo.",
    },
    skill = {
        title = "Use the skill",
        body = "The prompt asks what the skill needs: a target, a card or a place. Click the Target button on a unit, "
            .. "or answer with the prompt's buttons.",
    },
    relic_use = {
        title = "Use the relic",
        body = "A relic's action costs no action points and can be used once in an activation. "
            .. "Choose its target or its option on the prompt.",
    },
    granted = {
        title = "A granted action",
        body = "A card gives one of your units an extra action. The prompt says which unit and what it may do. "
            .. "Carry it out the same way as a normal move or attack.",
    },
    claim_order = {
        title = "End of the round",
        body = "Every unit has acted. Units within 1 inch of a husk now claim a relic: 10 mastery each. "
            .. "Defeating an enemy unit also scores mastery, equal to its cost. The first to 40 wins.\n\n"
            .. "The initiative player chooses which player claims first.",
    },
    relic = {
        title = "Claim a relic",
        body = "A claiming unit may take a relic: one of the cards on display, or the top of the relic deck. "
            .. "The relic's card docks under the unit's card, and its text applies from now on.",
    },
    initiative = {
        title = "The initiative bid",
        body = "A new round: every unit refreshes, you draw 2 cards and gain echo.\n\n"
            .. "The player without the initiative may bid a card to take it; the holder may answer with a card "
            .. "or give it up. The higher cost wins and both cards are banished. The initiative player decides who "
            .. "deploys and who activates first. Bid a card you can spare, or pass.",
    },
    bot = {
        title = "The bot's turn",
        body = "The bot is answering its own prompt. Watch the chat at the bottom left: it lists every move, "
            .. "roll and spell.\n\n"
            .. "If a prompt for you comes up during its turn, this panel will explain it.",
    },
    effect = {
        title = "A card asks a question",
        body = "A card's effect needs a choice from you. The yellow prompt at the top right says what it is; "
            .. "answer with its buttons, or by clicking the Target button on a unit.",
    },
    over = {
        title = "The game is over",
        body = "Clash ends at the end of a round once a player has 40 mastery.\n\n"
            .. "PLAY AGAIN at the right edge starts a new game. Try Easy without the tips next, then Normal.",
    },
}

---Exact decision type -> lesson key.
Tutorial.BY_TYPE = {
    setup_ready = "start",
    setup_bid_tiebreak_roll = "roll",
    mulligan = "mulligan",
    setup_bid = "bid",
    setup_bid_choice = "bid_choice",
    deployment_zone_choice = "zone",
    deploy_order = "deploy_order",
    deploy_select = "deploy",
    deploy_place = "deploy_place",
    deploy_equip_select = "equip",
    deploy_equip_target = "equip",
    deploy_swap_source = "equip",
    deploy_swap_target = "equip",
    action_first_activator = "first",
    action_select_unit = "activate",
    action_choose_action = "actions",
    action_charge_pick_target = "charge",
    die_roll = "attack_roll",
    retaliation_offer = "retaliation",
    swift_reaction = "swift",
    proactive_swift_window = "swift",
    knockback_decision = "push",
    pull_decision = "push",
    end_phase_claim_order = "claim_order",
    relic_claim = "relic",
    initiative_bid_challenger = "initiative",
    initiative_bid_holder = "initiative",
    action_use_fang = "relic_use",
    action_use_spelleater = "relic_use",
    everkeep_reliquary = "relic_use",
}

---Decision type PREFIX -> lesson key, tried in this order after BY_TYPE.
Tutorial.BY_PREFIX = {
    { "action_select_spell", "spell" },
    { "action_select_skill", "skill" },
    { "action_granted", "granted" },
}

---Is `pk` answered by a bot right now?
local function _bot_seat(pk)
    return type(pk) == "string" and State.bot_answers ~= nil and State.bot_answers(pk) == true
end

---The lesson for the game as it stands, or nil when nothing is to be said
---(the panel then keeps its last lesson). Pure: reads State only.
---@return string|nil key into Tutorial.LESSONS
function Tutorial.lesson_key()
    if State.game_result then
        return "over"
    end
    local d = State.pending_decision
    if d and type(d.type) == "string" then
        if _bot_seat(d.player_key) then
            return "bot"
        end
        local key = Tutorial.BY_TYPE[d.type]
        if key then
            return key
        end
        for _, row in ipairs(Tutorial.BY_PREFIX) do
            if d.type:sub(1, #row[1]) == row[1] then
                return row[2]
            end
        end
        return "effect"
    end
    local pl = State.placement
    if pl and type(pl.stage) == "string" and pl.stage ~= "done" then
        -- Before the start chain commits the game the stage already reads
        -- "terrain_size_large" with no decks: that is the layout, not a turn.
        local p = State.players and State.players[Tutorial.SEAT]
        if not (p and type(p.deck) == "table" and #p.deck > 0) then
            return "welcome"
        end
        local placing = (pl.turn == 2) and "player2" or "player1"
        if _bot_seat(placing) then
            return "bot_placing"
        end
        return (pl.stage == "husks") and "husks" or "terrain"
    end
    return nil
end

---One guarded XmlUI attribute write (no UI in a spec; safe before the XML is in).
local function _set(id, attr, value)
    local ui = rawget(_G, "UI")
    if ui == nil or ui.setAttribute == nil then
        return
    end
    pcall(ui.setAttribute, id, attr, value)
end

---Show or hide the tips panel.
---@param visible boolean
function Tutorial.show_panel(visible)
    _set(Tutorial.PANEL, "active", visible and "true" or "false")
end

---Play a lesson's narration clip, when it has one and the voice is on.
---@param key string
---@return boolean played
function Tutorial.play(key)
    local url = Tutorial.audio_url(key)
    local mp = rawget(_G, "MusicPlayer")
    if not Tutorial.voice or url == nil or mp == nil then
        return false
    end
    local lesson = Tutorial.LESSONS[key] or {}
    local ok = pcall(function()
        mp.setCurrentAudioclip({ url = url, title = "Tutorial: " .. tostring(lesson.title or key) })
        mp.play()
    end)
    return ok
end

---Paint lesson `key` on the panel; the first time it comes up, play its clip.
---@param key string
function Tutorial.paint(key)
    local lesson = Tutorial.LESSONS[key]
    if not lesson then
        return
    end
    Tutorial.current = key
    _set("engineTutorialTitle", "text", lesson.title)
    _set("engineTutorialBody", "text", lesson.body)
    Tutorial._hold = 0
    Tutorial._loading = 0
    if not Tutorial.seen[key] then
        Tutorial.seen[key] = true
        if Tutorial.play(key) then
            local secs = (Tutorial.DURATION[key] or 0) + Tutorial.HOLD_MARGIN_S
            Tutorial._hold = math.ceil(secs / Tutorial.TICK_S)
        end
    end
end

---Is the clip still being fetched? (MusicPlayer.player_status, guarded.)
local function _clip_loading()
    local mp = rawget(_G, "MusicPlayer")
    if mp == nil then
        return false
    end
    local ok, st = pcall(function()
        return mp.player_status
    end)
    return ok and st == "Loading"
end

---The wall clock in seconds, or nil when there is none. In TTS os.time() is
---fractional and real; the refresh timer is not a clock (measured live, S136:
---39 ticks of 0.4 s took 23 s while the decks were being laid out).
---@return number|nil
function Tutorial.wall()
    local o = rawget(_G, "os")
    local t = o and o.time and o.time() or nil
    if type(t) == "number" and t % 1 ~= 0 then
        return t
    end
    return nil
end

---S136: one refresh tick of the current clip. The count runs down by the
---time that really passed (by one tick where there is no clock), and not at
---all while the clip is still loading, up to LOAD_CAP_S.
local function _tick_hold()
    local t = Tutorial.wall()
    local was = Tutorial._wall
    Tutorial._wall = t
    if (Tutorial._hold or 0) <= 0 then
        return
    end
    local step = 1
    if t and was and t >= was then
        step = (t - was) / Tutorial.TICK_S
    end
    if _clip_loading() then
        Tutorial._loading = (Tutorial._loading or 0) + step
        if Tutorial._loading * Tutorial.TICK_S < Tutorial.LOAD_CAP_S then
            return
        end
    end
    Tutorial._hold = Tutorial._hold - step
end

---S136: must the bot wait? True while the clip of a WATCHED lesson plays --
---the narration is about what the bot is doing or about to do.
---@return boolean
function Tutorial.bot_must_wait()
    return Tutorial.on == true
        and (Tutorial._hold or 0) > 0
        and Tutorial.current ~= nil
        and Tutorial.WATCHED[Tutorial.current] == true
end

---Bring the panel in step with the game. Cheap; called on a timer while on.
---@return string|nil key the lesson now shown
function Tutorial.refresh()
    if not Tutorial.on then
        return nil
    end
    _tick_hold()
    local key = Tutorial.lesson_key()
    if key and key ~= Tutorial.current then
        -- S136 (owner): a clip is not cut off by the engine moving on. A
        -- WATCHED lesson plays out; a lesson about the player's own step
        -- changes only because the player did that step, and then it may go.
        local talking = (Tutorial._hold or 0) > 0
        if not (talking and Tutorial.WATCHED[Tutorial.current]) then
            Tutorial.paint(key)
        end
    end
    return Tutorial.current
end

---The timer: one refresh, then itself again, while the tutorial is on. The
---run id makes a stopped (or restarted) tutorial's old timer die quietly.
function Tutorial._loop(run)
    if not Tutorial.on or run ~= Tutorial._run then
        return
    end
    pcall(Tutorial.refresh)
    local wait = rawget(_G, "Wait")
    if wait ~= nil and wait.time ~= nil then
        wait.time(function()
            Tutorial._loop(run)
        end, Tutorial.TICK_S)
    end
end

---Turn the tips off: the panel goes, the game plays on.
function Tutorial.stop()
    Tutorial.on = false
    Tutorial.current = nil
    Tutorial._hold = 0
    Tutorial._run = (Tutorial._run or 0) + 1
    Tutorial.show_panel(false)
end

---Start the guided game: the Easy vs-Bot start (which seats the player at
---Red and opens the seeker panel), the tips panel, then the fixed seekers
---picked and confirmed for the player a moment later.
---@param player userdata|nil the Player who pressed the button
function Tutorial.start(player)
    if Bot and Bot.setup_vs_bot then
        Bot.setup_vs_bot(player, "easy")
    end
    Tutorial.on = true
    Tutorial.seen = {}
    Tutorial.current = nil
    Tutorial._run = (Tutorial._run or 0) + 1
    local run = Tutorial._run
    Tutorial.show_panel(true)
    Tutorial.paint("welcome")
    local function pick()
        if not Tutorial.on or run ~= Tutorial._run then
            return
        end
        local red = rawget(_G, "onSeekerRed_" .. Tutorial.SEEKERS.red)
        local blue = rawget(_G, "onSeekerBlue_" .. Tutorial.SEEKERS.blue)
        local confirm = rawget(_G, "onConfirmSeekers")
        if red and blue and confirm then
            red()
            blue()
            confirm()
        end
    end
    local wait = rawget(_G, "Wait")
    if wait ~= nil and wait.time ~= nil then
        wait.time(pick, 1.0)
    else
        pick()
    end
    Tutorial._loop(run)
end

---The tips panel's own "Hide tips" button.
function Tutorial.on_hide_click()
    Tutorial.stop()
    if printToAll then
        -- S244: no menu button brings the tips back mid-game (the menu is closed
        -- while a game runs); a new guided game does.
        printToAll("[Tutorial] Tips hidden. The game goes on. Learn to Play on the menu starts a new guided game.", {
            0.6,
            0.85,
            1,
        })
    end
end
