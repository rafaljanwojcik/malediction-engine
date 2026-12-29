-- WorkshopPlay: the Deck Workshop's test game (S400, stage D of the Workshop build).
--
-- WorkshopPlay.start(level, mine, counter, color) starts a solo game of your Workshop deck (Red) against the counter
-- deck shown (Blue), through the very chain the main menu's Play vs Bot uses for that level, then presets the Decks
-- screen so only READY is left to press:
--   1. the checks (nothing has changed yet when one refuses: the Workshop stays open and shows the reason);
--   2. the Workshop closes (AnalyserUI.close, which also cancels the agent link's request);
--   3. the start: "normal" = the menu's Normal button (setupVsBotHard: EngineMode.set_enabled(true), then
--      Bot.setup_vs_bot(player, "hard"); level key "hard" is the menu's Normal since S156); "hard" = the menu's Hard
--      button on a link already paired this session (setupVsAgent -> AgentLink.reuse_start(color): Bot.setup_vs_bot
--      quiet, the agent's flag on Blue, the hello on the kept token). Both end in Setup.start_standard (the table and
--      the SELECT YOUR SEEKERS panel);
--   4. both Seekers are picked (Setup.select_seeker, what the panel's tiles call) and confirmed into the Decks screen
--      (Setup.open_decks, what NEXT: DECKS calls when the Decks screen is wanted);
--   5. DecksUI.preset: Red = your deck (a custom deck), Blue = the counter (its Malediction Stats or top-ranked list,
--      or the built counter as a custom deck), both halves locked with the line "Deck Workshop test game".
-- READY then runs the normal Decks confirm (DecksUI.confirm -> Setup.confirm_decks), the loading bar and START THE
-- GAME. Nothing here changes how a game from the menu starts or plays: it only calls what the menu's buttons call.
--
-- Every function is a field of this one table (the built script shares one budget of top-level locals).

WorkshopPlay = WorkshopPlay or {}

do
    local P = WorkshopPlay

    P.LEVELS = { normal = "Normal", hard = "Hard" }
    ---The plain reasons a start is refused (the Workshop's status line shows them).
    P.TEXT = {
        level = "Pick Play vs Normal or Play vs Hard (agent).",
        mine = "Load or build your deck first.",
        counter = "There is no counter deck to play against.",
        seeker = "This Seeker cannot be set up on the table.",
        no_game = "The game cannot be started from here in this build.",
        not_paired = "Pair your agent first: go back to the menu and open the Deck Workshop again to pair it.",
        busy = "Your agent is still attached to another game: go back to the menu and pair it again.",
        no_decks = "The Decks screen did not open: press PLAY AGAIN to go back to the menu.",
    }
    ---The last test game started: { level, mine_seeker, counter = { seeker, kind, name, built } }. For drivers.
    P.last = nil

    function P._say(msg)
        local p = rawget(_G, "printToAll")
        if p then
            pcall(p, msg, { r = 0.6, g = 0.85, b = 1 })
        end
    end

    function P._link()
        local l = rawget(_G, "AgentLink")
        return type(l) == "table" and l or nil
    end

    ---Is the agent link paired and free for a new game (AgentLink.reuse_start's own condition, read before anything
    ---changes, so a refusal leaves the Workshop as it was)? Second value: the refusal's reason.
    ---@return boolean
    ---@return string|nil
    function P.agent_ready()
        local l = P._link()
        if not (l and type(l.paired) == "function" and type(l.reuse_start) == "function") then
            return false, P.TEXT.not_paired
        end
        local ok, paired = pcall(l.paired)
        if not (ok and paired == true) then
            return false, P.TEXT.not_paired
        end
        if l.game_id ~= nil or l.hello_done == true or l.hello_busy == true then
            return false, P.TEXT.busy
        end
        return true, nil
    end

    function P._seeker_ok(key)
        local setup = rawget(_G, "Setup")
        if type(key) ~= "string" or type(setup) ~= "table" or not setup.seeker_name then
            return false
        end
        return setup.seeker_name(key) ~= nil
    end

    ---Why a test game cannot start now (nil: it can).
    ---@return string|nil
    function P.refusal(level, mine, counter)
        if not P.LEVELS[level] then
            return P.TEXT.level
        end
        if type(mine) ~= "table" or type(mine.cards) ~= "table" or next(mine.cards) == nil then
            return P.TEXT.mine
        end
        if type(counter) ~= "table" or type(counter.cards) ~= "table" or next(counter.cards) == nil then
            return P.TEXT.counter
        end
        if not (P._seeker_ok(mine.seeker) and P._seeker_ok(counter.seeker)) then
            return P.TEXT.seeker
        end
        local bot, setup, decks = rawget(_G, "Bot"), rawget(_G, "Setup"), rawget(_G, "DecksUI")
        if
            not (
                type(bot) == "table"
                and bot.setup_vs_bot
                and type(setup) == "table"
                and setup.select_seeker
                and setup.open_decks
                and type(decks) == "table"
                and decks.preset
            )
        then
            return P.TEXT.no_game
        end
        if level == "hard" then
            local ok, why = P.agent_ready()
            if not ok then
                return why
            end
        end
        return nil
    end

    ---The Decks screen's preset for the two decks (DecksUI.preset's argument).
    function P.preset_of(mine, counter)
        local kind = counter.kind
        if kind ~= "community" and kind ~= "ranked" and kind ~= "custom" then
            kind = "official"
        end
        return {
            red = {
                seeker = mine.seeker,
                kind = "custom",
                name = "Custom",
                cards = mine.cards,
                faces = (type(mine.custom) == "table" and mine.custom.faces) or {},
            },
            blue = {
                seeker = counter.seeker,
                kind = kind,
                name = counter.name,
                cards = counter.cards,
                faces = {},
                built = counter.built == true,
            },
        }
    end

    ---Re-fetch the clicking Player by colour (TTS userdata is never kept).
    function P._player(color)
        if type(color) ~= "string" then
            return nil
        end
        local p = nil
        pcall(function()
            p = Player[color]
        end)
        return p
    end

    ---Step 3: the menu's start for the level. Returns true, or false and why (nothing started).
    function P._start_game(level, color)
        if level == "hard" then
            if not P._link().reuse_start(color) then
                return false, P.TEXT.busy
            end
            return true
        end
        -- the menu's Normal button: setupVsBotHard, whose EngineMode route ("engine_on") switches the engine on first
        local mode = rawget(_G, "EngineMode")
        if type(mode) == "table" and type(mode.set_enabled) == "function" and mode.enabled ~= true then
            mode.set_enabled(true)
        end
        -- (quiet: the menu's line tells the player to pick Seekers, which is done here; our own line follows)
        Bot.setup_vs_bot(P._player(color), "hard", true)
        return true
    end

    ---Start a test game. `level` "normal" | "hard"; `mine` = AnalyserUI.mine_for_play() ({ seeker, cards, custom,
    ---kind = "custom" }); `counter` = AnalyserUI.counter_for_play() ({ seeker, kind = "community" | "ranked" |
    ---"custom", name, cards, built }); `color` the clicking colour (seated at Red, as the menu's buttons do).
    ---@return boolean started
    ---@return string|nil why a plain reason when not started
    function P.start(level, mine, counter, color)
        local why = P.refusal(level, mine, counter)
        if why then
            return false, why
        end
        -- (2) the Workshop goes; its close cancels the link's request
        local A = rawget(_G, "AnalyserUI")
        if A and A.close then
            pcall(A.close, true)
        end
        local ok, started, swhy = pcall(P._start_game, level, color)
        if not ok then
            return false, "the game could not start: " .. tostring(started)
        end
        if not started then
            -- nothing was started: the Workshop comes back as it was
            if A and A.open then
                pcall(A.open, color)
            end
            return false, swhy
        end
        -- (4) the Seekers, as the panel's tiles and NEXT: DECKS do
        Setup.select_seeker("red", mine.seeker)
        Setup.select_seeker("blue", counter.seeker)
        if not Setup.open_decks() then
            return false, P.TEXT.no_decks
        end
        -- (5) the decks, locked
        local okp, pwhy = DecksUI.preset(P.preset_of(mine, counter))
        if not okp then
            return false, "the decks could not be set: " .. tostring(pwhy)
        end
        P.last = {
            level = level,
            mine_seeker = mine.seeker,
            counter = {
                seeker = counter.seeker,
                kind = counter.kind,
                name = counter.name,
                built = counter.built == true,
            },
        }
        P._say(
            "[Workshop] Test game against "
                .. ((level == "hard") and "your agent (Hard)" or "the Normal bot")
                .. ": your deck plays Red, the counter deck plays Blue. Press READY on the Decks screen."
        )
        return true, nil
    end
end
