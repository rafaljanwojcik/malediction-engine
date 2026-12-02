-- S35 pre-Stage-3 repairs: one husk-id namespace, a machine-readable signal
-- when a decision callback throws, and a scan that stops the next stray
-- State field from appearing.
--
-- MG-1  THREE generators wrote `husk_N` ids into ONE namespace:
--   Placement.confirm_pending / Placement.auto_place_husks (State._husk_counter),
--   Endgame._next_husk_id (a module-local in endgame.lua) and State.add_test_husk
--   (a module-local in state.lua). State.init() reset State.husks but no counter.
--   A relic can ONLY be claimed off a husk, and claim_relic -> remove_husk deletes
--   that entry, so EVERY defeat-spawn is preceded by a claim: the endgame counter
--   re-issues an id that placement already used, State.husks silently loses an
--   entry, and the orphaned standee drops out of Placement.spawn_husk_at's
--   `in_use` set so the next spawn re-picks a model already on the battlefield.
--   Endgame.get_active_husks then undercounts, which is what
--   check_win_conditions' relic-dominance gate (`#active_husks == 0`) and
--   process_end_phase's short-circuit both read.
--
-- B-2   State.resolve_decision pcalls the callback and records the error on
--   State._last_decision_drain_error -- a last-writer-wins string with no
--   counter. State.note_decision_gave_up exists precisely because a Stage 3 bot
--   cannot read chat, but it was wired at three sites covering 5 of ~67 decision
--   types. A throwing callback left the flow with no prompt, an empty queue, and
--   State._decision_gave_up still nil. Separately: Endgame.claim_relic indexed
--   `source.type` with no guard, so a source-less answer to `relic_claim` threw
--   out of the callback and the alternating claim round never resumed.
--
-- MG-4  State.initiative_player had ZERO production writers -- only
--   lua/test_harness.lua's placement.flow scenario -- and was absent from both
--   State.init() and State.serialize(), so nothing could clear it. Placement
--   reads `State.initiative_player or State.initiative`. The durable half of the
--   fix is the source-relationship scan below.
require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("endgame")
require("phases")
require("terrain")
require("placement")
require("bridge")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S35 pre-Stage-3 repairs", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
    end)

    ---@return string|nil
    local function find_relic_name()
        if CARD_DB then
            for name, data in pairs(CARD_DB) do
                if data.card_type == "relic" then
                    return name
                end
            end
        end
        return nil
    end

    ---@return number
    local function count_husks()
        local n = 0
        for _ in pairs(State.husks) do
            n = n + 1
        end
        return n
    end

    -- =========================================================
    -- MG-1 — one husk-id namespace, one generator
    -- =========================================================
    describe("MG-1 husk id generation", function()
        it("draws Endgame._next_husk_id from State._husk_counter, the counter placement uses", function()
            State._husk_counter = 7
            local id = Endgame._next_husk_id()
            assert.are.equal(
                8,
                State._husk_counter,
                "the endgame generator kept its own module-local counter, so placement's ids and its own "
                    .. "ids are two sequences fighting over one namespace"
            )
            assert.are.equal("husk_8", id)
        end)

        it("draws State.add_test_husk from the same counter", function()
            State._husk_counter = 2
            local id = State.add_test_husk({ position = { 0, 1, 0 } })
            assert.are.equal(3, State._husk_counter)
            assert.are.equal("husk_3", id)
        end)

        it("resets the counter in State.init(), beside State.husks", function()
            State._husk_counter = 41
            State.init()
            assert.are.equal(
                0,
                State._husk_counter,
                "State.init() empties State.husks; a counter that survives it (or, before the fix, one "
                    .. "State.init() cannot reach at all) is the other half of the same reset"
            )
        end)

        it("leaves FOUR husks with four distinct standees after a claim and a defeat-spawn", function()
            local relic = find_relic_name()
            assert.is_not_nil(relic, "no relic in CARD_DB to claim")

            -- Line the shared counter up with wherever the endgame generator is
            -- standing, so the collision is deterministic in both trees (the
            -- endgame module-local is a suite-lifetime value).
            local probe = Endgame._next_husk_id()
            local n = tonumber(probe:match("(%d+)$"))
            assert.is_not_nil(n, "husk ids are `husk_<n>`")
            State.husks[probe] = nil
            State._husk_counter = n

            -- Setup's four husks: the tray holds four standees, and each placed
            -- husk carries the GUID of the one that was dragged out (exactly
            -- what Placement.confirm_pending writes).
            local guids = { "hg1", "hg2", "hg3", "hg4" }
            State.husk_tray = {}
            for _, g in ipairs(guids) do
                State.husk_tray[g] = { position = { x = -20, y = 1, z = 0 }, rotation_y = 0 }
            end
            local placed = {}
            for i, g in ipairs(guids) do
                State._husk_counter = State._husk_counter + 1
                local hid = "husk_" .. State._husk_counter
                State.husks[hid] = { guid = g, position = { i * 6, 1, 0 }, relic_name = nil, active = true }
                table.insert(placed, hid)
            end
            assert.are.equal(4, count_husks(), "precondition: setup placed four husks")

            -- A relic can only be claimed off a husk, and the claim removes it.
            local claimed_husk = placed[3]
            local uid = State.add_test_unit({
                owner = "player1",
                position = { State.husks[claimed_husk].position[1], 1, 0 },
            })
            State.relic_deck = { relic }
            local ok = Endgame.claim_relic(uid, claimed_husk, { type = "deck" })
            assert.is_true(ok, "precondition: the claim must succeed or the sequence never reaches the spawn")
            assert.are.equal(3, count_husks(), "precondition: the claim removed that husk")

            -- ...and now a unit dies and drops a husk.
            local spawned = Endgame.spawn_husk({ 30, 1, 30 }, relic)
            assert.is_not_nil(spawned, "the tray still holds a free standee")

            assert.are.equal(
                4,
                count_husks(),
                "the defeat-spawn re-issued an id placement had already used, so it OVERWROTE a live husk: "
                    .. "get_active_husks now undercounts, and relic dominance (#active_husks == 0) fires early"
            )
            local seen = {}
            for hid, husk in pairs(State.husks) do
                assert.is_not_nil(husk.guid, hid .. " has no standee")
                assert.is_nil(seen[husk.guid], "two husks are bound to standee " .. tostring(husk.guid))
                seen[husk.guid] = hid
            end
        end)

        it("never overwrites a live husk even when the counter is behind the table", function()
            -- The counter is not serialized, so a reload runs State.init()
            -- (counter 0) and then State.deserialize restores husk_1..husk_4.
            -- The generator alone cannot know that; the collision check can.
            --
            -- ⚠️ HONEST ABOUT ITS RED. This one passed TRIVIALLY on the
            -- pre-fix tree -- endgame's module-local counter ignored
            -- State._husk_counter entirely and was already well past 1 by this
            -- point in the file. It goes red under the mutation it is actually
            -- for: deleting the `while State.husks[husk_id]` loop from
            -- Endgame.spawn_husk once the generators share a counter (measured
            -- S35: husk_1 clobbered, hg1 orphaned, 1 entry instead of 2).
            State.husks["husk_1"] = { guid = "hg1", position = { 0, 1, 0 }, active = true }
            State._husk_counter = 0
            local spawned = Endgame.spawn_husk({ 5, 1, 5 }, nil)
            assert.are_not.equal("husk_1", spawned, "the spawn clobbered the restored husk")
            assert.are.equal("hg1", State.husks["husk_1"].guid, "husk_1 lost its standee")
            assert.are.equal(2, count_husks())
        end)

        it("does not let add_test_husk clobber a restored husk either", function()
            -- Same reload shape, through the OTHER generator: the in-TTS
            -- harness seeds husks with this helper on top of whatever the
            -- restored save is carrying.
            State.husks["husk_1"] = { guid = "hg1", position = { 0, 1, 0 }, active = true }
            State._husk_counter = 0
            local hid = State.add_test_husk({ position = { 9, 1, 9 } })
            assert.are_not.equal("husk_1", hid, "the seeded husk clobbered the restored one")
            assert.are.equal("hg1", State.husks["husk_1"].guid, "husk_1 lost its standee")
            assert.are.equal(2, count_husks())
        end)

        it("the PLACEMENT mint site survives the same reload shape", function()
            -- The residual the fix round could not reach from its own file
            -- set: both Placement generators minted inline, so a reload --
            -- which resets the counter via State.init but restores the husks
            -- via State.deserialize -- re-minted a live id through placement
            -- rather than through endgame. Every site now goes through the one
            -- generator, so this is the shared guard, tested at the seam the
            -- placement path uses.
            for i = 1, 4 do
                State.husks["husk_" .. i] = { guid = "g" .. i, position = { i, 1, 0 }, active = true }
            end
            State._husk_counter = 0

            local minted = State.next_husk_id()
            State.husks[minted] = { guid = "gNEW", position = { 9, 1, 9 }, active = true }

            assert.are.equal(5, count_husks(), "the restored four must survive the new mint")
            assert.are.equal("gNEW", State.husks[minted].guid)
            for i = 1, 4 do
                assert.are.equal("g" .. i, State.husks["husk_" .. i].guid, "husk_" .. i .. " was clobbered")
            end
        end)
    end)

    -- =========================================================
    -- B-2 — a throwing callback must SAY it stranded the flow
    -- =========================================================
    describe("B-2 give-up signal on a throwing decision callback", function()
        it("records the give-up, naming the decision type", function()
            local before = State._decision_gave_up_count
            State.set_pending_decision({
                type = "s35_thrower",
                callback = function()
                    error("boom")
                end,
            })
            State.resolve_decision("anything")

            assert.is_nil(State.pending_decision, "precondition: the slot is empty")
            assert.are.equal(
                "s35_thrower",
                State._decision_gave_up,
                "the flow is over and its callback will never complete -- the one channel a bot can read "
                    .. "said nothing, leaving State._last_decision_drain_error (last-writer-wins, no counter)"
            )
            assert.are.equal("callback_threw", State._decision_gave_up_reason)
            assert.are.equal(before + 1, State._decision_gave_up_count, "and the count must be monotonic")
        end)

        it("fires on_decision_gave_up so the signal is push, not only poll", function()
            local seen = nil
            Events.on("on_decision_gave_up", function(payload)
                seen = payload
            end, { source_id = "s35_prestage3_threw" })
            State.set_pending_decision({
                type = "s35_thrower_push",
                callback = function()
                    error("boom")
                end,
            })
            State.resolve_decision(nil)
            Events.off("s35_prestage3_threw")

            assert.is_not_nil(seen, "no push signal for the give-up a bot is most likely to cause")
            assert.are.equal("s35_thrower_push", seen.type)
            assert.are.equal("callback_threw", seen.reason)
        end)

        it("stays silent when the callback simply returns", function()
            State.set_pending_decision({ type = "s35_clean", callback = function() end })
            State.resolve_decision("ok")
            assert.is_nil(
                State._decision_gave_up,
                "a healthy resolve raised the engine-health alarm; a polling bot reads that as a fault"
            )
        end)

        it("refuses a non-table source in Endgame.claim_relic instead of throwing", function()
            local relic = find_relic_name()
            local hid = State.add_test_husk({ husk_id = "h_guard", position = { 0, 1, 0 } })
            local uid = State.add_test_unit({ owner = "player1", position = { 0, 1, 0 } })
            State.relic_deck = { relic }

            local ok, refused, reason = pcall(Endgame.claim_relic, uid, hid, nil)
            assert.is_true(ok, "claim_relic threw on a source-less call: " .. tostring(refused))
            assert.is_false(refused)
            assert.is_string(reason)
            assert.is_not_nil(State.husks[hid], "a refused claim must not remove the husk")
            assert.are.equal(1, #State.relic_deck, "a refused claim must not draw")

            local ok2, refused2 = pcall(Endgame.claim_relic, uid, hid, "display")
            assert.is_true(ok2, "claim_relic threw on a string source: " .. tostring(refused2))
            assert.is_false(refused2)
        end)

        it("keeps the alternating claim round alive when an answer omits `source`", function()
            local relic = find_relic_name()
            local hid = State.add_test_husk({ husk_id = "h_round", position = { 0, 1, 0 } })
            local uid = State.add_test_unit({ owner = "player1", position = { 0, 1, 0 } })
            State.relic_display = { relic }
            State.relic_deck = {}
            State._last_decision_drain_error = nil

            Endgame._claiming_round("player1", "player2", false, false, nil)
            assert.are.equal("relic_claim", State.pending_decision and State.pending_decision.type)

            -- A plausible bot envelope, one field short.
            State.resolve_decision({ unit_id = uid, husk_id = hid })

            assert.is_nil(
                State._last_decision_drain_error,
                "the callback threw out of the claim round: no prompt, empty queue, end_phase frozen"
            )
            assert.is_not_nil(State.husks[hid], "the refused claim must leave the husk in play")
            assert.are.equal(
                "relic_claim",
                State.pending_decision and State.pending_decision.type,
                "the round must come back and ask again rather than strand"
            )
        end)
    end)

    -- =========================================================
    -- MG-4 — no State field without an init() home
    -- =========================================================
    describe("MG-4 State field hygiene", function()
        ---@param path string
        ---@return string
        local function read_file(path)
            local fh = io.open(path, "r")
            assert.is_not_nil(fh, "could not read " .. path)
            local src = fh:read("*a")
            fh:close()
            return src
        end

        ---Strip a Lua line comment, leaving string literals containing `--`
        ---alone. Both scans below run on CODE only: a doc block that NAMES the
        ---field it is explaining must not read as a write.
        ---@param line string
        ---@return string
        local function strip_comment(line)
            if line:match("^%s*%-%-") then
                return ""
            end
            local i = line:find("%-%-")
            while i do
                local head = line:sub(1, i - 1)
                local _, dq = head:gsub('"', "")
                local _, sq = head:gsub("'", "")
                if dq % 2 == 0 and sq % 2 == 0 then
                    return head
                end
                i = line:find("%-%-", i + 2)
            end
            return line
        end

        ---Every `State.<name> =` assignment in one file, as name -> {"path:line"}.
        ---@param path string
        ---@param into table|nil
        ---@return table
        local function scan_state_writes(path, into)
            local writes = into or {}
            local src = read_file(path)
            local lineno = 0
            for line in src:gmatch("([^\r\n]*)\r?\n") do
                lineno = lineno + 1
                for name in strip_comment(line):gmatch("State%.([%w_]+)%s*=[^=]") do
                    writes[name] = writes[name] or {}
                    table.insert(writes[name], path .. ":" .. lineno)
                end
            end
            return writes
        end

        it(
            "State.initiative_player has no reader and no writer left (S66 / G8 removed the alias MG-4 used to clear)",
            function()
                -- MG-4 made State.init() clear the field because Placement read
                -- `State.initiative_player or State.initiative`. S66 removed the
                -- reader and the reset with it: the field is simply gone.
                State.init()
                assert.is_nil(State.initiative_player)
                assert.is_nil(
                    read_file("lua/placement.lua"):find("State.initiative_player", 1, true),
                    "the reader is gone"
                )
                assert.is_nil(read_file("lua/state.lua"):find("State.initiative_player", 1, true), "the reset is gone")
            end
        )

        it("does not let the placement.flow harness scenario leak State.initiative_player", function()
            local writes = scan_state_writes("lua/test_harness.lua")
            assert.is_nil(
                writes.initiative_player and writes.initiative_player[1],
                "the harness pinned a field with zero production writers and never cleaned it up; drive the "
                    .. "scenario from State.initiative, the way production does"
            )
        end)

        -- The durable half of MG-4: the scan is what stops the FIFTH stray
        -- field appearing. Every `State.<name> =` assignment target in the
        -- shipped tree must have a home in State.init() or a stated reason not
        -- to. lua/_build_order.txt is the file set that actually ships, so a new
        -- module is covered the moment it is buildable.
        local EXEMPT = {
            _decision_auto_resolver = "install-once hook (test harness / specs). State.init() runs on every "
                .. "onLoad, so clearing it there would UNINSTALL the resolver rather than reset state.",
            _on_pending_decision = "install-once UI render hook (main.lua). Same reason as "
                .. "_decision_auto_resolver: init() must not uninstall the renderer.",
            _noting_gave_up = "self-clearing re-entrancy latch inside State.note_decision_gave_up -- set true "
                .. "and back to false within the one call, so it cannot survive for init() to reset.",
            ATTENTION_CLASSES = "S92 (RP-10) module CONSTANT (the attention signal's class vocabulary), "
                .. "written once at load; not state.",
            ATTENTION_LOG_MAX = "S92 (RP-10) module CONSTANT (the attention log's bound), written once at load.",
            on_attention = "S92 (RP-10) install-once push hook for the attention signal (the bot's loop). "
                .. "Same reason as _decision_auto_resolver: init() runs at every game boundary and must not "
                .. "uninstall it.",
            _bot_driving = "S92 (M5-ctl-10) session property written only by State.set_bot_driving "
                .. "(Bot.start / Bot.stop). Like the bot roster's loop it outlives a game boundary, so "
                .. "init() must not clear it -- a running loop would silently stop being asked.",
            UNDO_DIRECT = "S182 module SWITCH (undo_is_clean's live-table fast pass), written once at load; "
                .. "not state.",
            _stock_serialize = "S182 module CONSTANT (the stock State.serialize, for the identity test of "
                .. "State._undo_direct_foreign), written once at load; not state.",
            deployment_player = "writer-only (bidding.lua, setup.lua); ZERO readers anywhere in lua/ "
                .. "(register row D-17, pinned by spec/setup_spec.lua). A stale value is unreadable.",
        }

        it("gives every State.<field> assignment in lua/ an init() home or a stated exemption", function()
            local order = read_file("lua/_build_order.txt")
            local files = {}
            for line in order:gmatch("[^\r\n]+") do
                line = line:gsub("%s+$", "")
                if line ~= "" then
                    table.insert(files, "lua/" .. line)
                end
            end
            assert.is_true(#files > 20, "the build order looks truncated: " .. #files .. " files")

            local state_src = read_file("lua/state.lua")
            local init_open = state_src:find("function State.init()", 1, true)
            assert.is_not_nil(init_open, "State.init() moved -- this scan needs a new anchor")
            local init_close = state_src:find("\nend", init_open, true)
            local init_body = state_src:sub(init_open, init_close)

            local writes = {}
            for _, path in ipairs(files) do
                scan_state_writes(path, writes)
            end
            assert.is_not_nil(writes.round, "the scan found no State.round write -- the pattern is broken")

            local stray = {}
            for name, sites in pairs(writes) do
                if not init_body:find("State." .. name, 1, true) and not EXEMPT[name] then
                    table.insert(stray, name .. " (" .. #sites .. " writes, first " .. sites[1] .. ")")
                end
            end
            table.sort(stray)
            assert.are.equal(
                0,
                #stray,
                "State fields written in lua/ with no home in State.init() and no stated exemption: "
                    .. table.concat(stray, ", ")
                    .. " -- add the field to State.init() (so a reset can clear it) or to this spec's EXEMPT "
                    .. "table with the reason it must survive one"
            )

            -- Keep the exemption list honest: an entry that has gained an
            -- init() home, or lost its last writer, is stale.
            local stale = {}
            for name in pairs(EXEMPT) do
                if init_body:find("State." .. name, 1, true) then
                    table.insert(stale, name .. " (now reset by State.init())")
                elseif not writes[name] then
                    table.insert(stale, name .. " (no writers left in lua/)")
                end
            end
            table.sort(stale)
            assert.are.equal(0, #stale, "stale EXEMPT entries: " .. table.concat(stale, ", "))
        end)
    end)

    -- =========================================================
    -- RP-9 — a bot's seat must not pull the human across
    -- =========================================================
    describe("RP-9 bot seats do not move the human", function()
        ---Seat one human at Red and hand back what changeColor was asked for.
        ---@return table calls list of target colours, in order
        local function seat_one_human_at_red()
            local calls = {}
            _G.Player = {
                Red = {
                    seated = true,
                    changeColor = function(target)
                        table.insert(calls, target)
                    end,
                },
                Blue = { seated = false },
            }
            _G.getSeatedPlayers = function()
                return { "Red" }
            end
            return calls
        end

        before_each(function()
            State.init()
            State.hot_seat = true
            State.players.player1.color = "Red"
            State.players.player2.color = "Blue"
        end)

        it("a decision routed to a HUMAN seat still moves the human (the regression control)", function()
            local calls = seat_one_human_at_red()

            Bridge.switch_seat_for_player("player2")

            assert.are.same({ "Blue" }, calls, "hot-seat play between two humans must still hand off")
        end)

        it("a decision routed to a BOT seat does NOT move the human", function()
            -- RP-9: State._on_pending_decision switches the seat for EVERY
            -- decision carrying a player_key. Correct while both seats are
            -- human; the moment one is a bot it drags the human's camera into
            -- the bot's seat -- and, because seating you AS that player shows
            -- you that player's hand, it also shows you the bot's hand.
            State.bot_players.player2 = true
            local calls = seat_one_human_at_red()

            Bridge.switch_seat_for_player("player2")

            assert.are.same({}, calls, "the human must stay in their own seat when the bot is asked")
        end)

        it("State.is_bot answers for both seats and survives a nil pk", function()
            assert.is_false(State.is_bot("player1"))
            assert.is_false(State.is_bot("player2"))
            assert.is_false(State.is_bot(nil))
            State.bot_players.player2 = true
            assert.is_true(State.is_bot("player2"))
            assert.is_false(State.is_bot("player1"))
        end)

        it(
            "State.init clears the bot roster (onLoad: no session yet); the in-VM reset carries it -- see s49",
            function()
                State.bot_players.player2 = true
                State.init()
                assert.is_false(State.is_bot("player2"))
            end
        )
    end)
end)
