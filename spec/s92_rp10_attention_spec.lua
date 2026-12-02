-- S92 (Stage 3 M5, RP-10): THE TABLE-REPAIR LINES -- an attention signal, the
-- retries in front of it, and the by-name hand primitive.
--
-- Until S92, eighteen chat lines told a human to fix the table by hand ("move
-- it by hand") and nothing else knew it had happened: the bot cannot read chat
-- and the HUD showed nothing. Pinned here:
--
--  A. `State.note_attention` -- the signal (fields, monotonic count, bounded
--     log, never serialized, reset by State.init, the hook, re-entrancy), and
--     every decision give-up raising it as class "gave_up".
--  B. the HUD precedence (ruling M5-ctl-1): "Table check: <card> — <believed>"
--     in the hint line for ~10 s, then the phase hint again.
--  C. class (a), the retry: `Bridge.retry_physical` and its first customer
--     `Bridge.discard_hand_card_with_retry`, driven through Spelleater -- a
--     retry that lands on the 2nd try raises nothing, a spent retry raises
--     once, a headless "no hand zone" stays silent, a throw is a desync.
--  D. class (a'), `Bridge.move_attachment_card_to_hand` -- the same-name DECOY
--     the replacement keeps at the same anchor is never taken (S27's
--     neighbour-copy bug in a new place), driven through Decree of Valcaris;
--     and Demanifest's two unbound same-name copies both reach the hand.
--  E. class (b), the desyncs: the swap rollback and the relic carrier with no
--     GUID each raise "desync".
--  F. the census fence: every "by hand" / "manually" chat line in lua/ sits
--     next to an attention call, or is exempt with a reason.

require("config")
require("cards")
require("state")
require("events")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("actions")
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("effects.legacies")
require("effects.active_relics")
require("phases")
require("terrain")
require("endgame")
require("bridge")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

---@param path string
---@return string
local function read_file(path)
    local fh = assert(io.open(path, "r"), "could not read " .. path)
    local src = fh:read("*a")
    fh:close()
    return src
end

---Every printToAll line from here on, in order.
---@return string[]
local function capture_prints()
    local lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
    return lines
end

---@param lines string[]
---@param needle string
---@return integer
local function count_lines(lines, needle)
    local n = 0
    for _, l in ipairs(lines) do
        if l:find(needle, 1, true) then
            n = n + 1
        end
    end
    return n
end

-- =====================================================================
-- A. The signal
-- =====================================================================
describe("S92 A: State.note_attention", function()
    before_each(function()
        State.init()
    end)

    after_each(function()
        State.on_attention = nil
    end)

    it("starts empty after State.init", function()
        assert.are.equal(0, State._attention_count)
        assert.is_nil(State._attention_last)
        assert.are.same({}, State._attention_log)
        assert.is_nil(State._attention_hint)
    end)

    it("records the info, counts monotonically, and returns the count", function()
        local n1 = State.note_attention({
            source = "Deadly Bargain",
            card = "Great Shield",
            seat = "player1",
            class = "retry_failed",
            believed = "in player1's discard pile",
        })
        local n2 = State.note_attention({ source = "Barter", class = "desync" })
        assert.are.equal(1, n1)
        assert.are.equal(2, n2)
        assert.are.equal(2, State._attention_count)
        assert.are.same({ source = "Barter", class = "desync", count = 2 }, State._attention_last)
        assert.are.same({
            source = "Deadly Bargain",
            card = "Great Shield",
            seat = "player1",
            class = "retry_failed",
            believed = "in player1's discard pile",
            count = 1,
        }, State._attention_log[1])
    end)

    it("normalises an unknown class to desync, and a missing info table to an engine desync", function()
        State.note_attention({ source = "X", class = "bogus" })
        assert.are.equal("desync", State._attention_last.class)
        State.note_attention(nil)
        assert.are.equal("desync", State._attention_last.class)
        assert.are.equal("engine", State._attention_last.source)
    end)

    it("keeps a BOUNDED log of the last ATTENTION_LOG_MAX, oldest first", function()
        for i = 1, State.ATTENTION_LOG_MAX + 3 do
            State.note_attention({ source = "s" .. i })
        end
        assert.are.equal(State.ATTENTION_LOG_MAX, #State._attention_log)
        assert.are.equal("s4", State._attention_log[1].source)
        assert.are.equal(State.ATTENTION_LOG_MAX + 3, State._attention_count, "the count is not bounded")
    end)

    it("is NOT serialized: no attention field rides into a save or the undo snapshot", function()
        State.note_attention({ source = "X" })
        for k in pairs(State.serialize()) do
            assert.is_nil(tostring(k):find("attention"), "serialized field " .. tostring(k))
        end
        local snap = State.snapshot()
        State.note_attention({ source = "Y" })
        State.restore_snapshot(snap)
        assert.are.equal(2, State._attention_count, "a snapshot restore does not rewind engine health")
        assert.are.equal("Y", State._attention_last.source)
    end)

    it("State.init resets the fields but keeps the session hook installed", function()
        local hook = function() end
        State.on_attention = hook
        State.note_attention({ source = "X" })
        State._attention_hint = { text = "t", count = 1 }
        State.init()
        assert.are.equal(0, State._attention_count)
        assert.is_nil(State._attention_last)
        assert.are.same({}, State._attention_log)
        assert.is_nil(State._attention_hint)
        assert.are.equal(hook, State.on_attention, "the hook is a session property, like State.bot_players")
    end)

    it("calls the on_attention hook with the info; a throwing hook does not escape", function()
        local seen = {}
        State.on_attention = function(info)
            table.insert(seen, info)
        end
        State.note_attention({ source = "A", card = "C" })
        assert.are.equal(1, #seen)
        assert.are.equal("C", seen[1].card)
        assert.are.equal(1, seen[1].count)

        State.on_attention = function()
            error("bad bot")
        end
        assert.has_no.errors(function()
            State.note_attention({ source = "B" })
        end)
        assert.are.equal(2, State._attention_count)
        assert.is_false(State._noting_attention, "the latch is released after a throwing hook")
    end)

    it("is re-entrancy bounded: a hook that raises again is counted but not re-hooked", function()
        local hooked = 0
        State.on_attention = function()
            hooked = hooked + 1
            State.note_attention({ source = "nested" })
        end
        State.note_attention({ source = "outer" })
        assert.are.equal(1, hooked, "the nested raise did not re-enter the hook")
        assert.are.equal(2, State._attention_count, "but it WAS counted -- the count must not lie")
        assert.are.equal("nested", State._attention_last.source)
    end)

    it("every decision give-up raises it as class gave_up (both re-raise lines included)", function()
        State.note_decision_gave_up("claim_relic", "unrecognised_answer_streak")
        assert.are.equal(1, State._attention_count)
        assert.are.equal("gave_up", State._attention_last.class)
        assert.are.equal("claim_relic", State._attention_last.card)
        assert.is_truthy(State._attention_last.believed:find("no prompt is up", 1, true))
        -- The two re-raise lines route through note_decision_gave_up.
        local phases_src = read_file("lua/phases.lua")
        local terminal = phases_src:match("local function _give_up_terminal.-\nend\n")
        assert.is_truthy(terminal and terminal:find("State.note_decision_gave_up", 1, true))
        local state_src = read_file("lua/state.lua")
        local enter = state_src:match("local function _auto_resolve_enter.-\nend\n")
        assert.is_truthy(
            enter and enter:find('State.note_decision_gave_up(decision_type, "auto_resolve_depth")', 1, true)
        )
    end)
end)

-- =====================================================================
-- B. The HUD precedence
-- =====================================================================
describe("S92 B: the attention takes the hint line for ATTENTION_HINT_SECONDS", function()
    local hint_writes

    before_each(function()
        State.init()
        State.current_phase = "action"
        hint_writes = {}
        _G.UI.setAttribute = function(id, attr, value)
            if id == "engineHintText" and attr == "text" then
                table.insert(hint_writes, value)
            end
        end
        _tts_mock.wait_time_defer(true)
    end)

    it("shows 'Table check: <card> — <believed>' at once, holds it through update, then clears", function()
        State.note_attention({ source = "Deadly Bargain", card = "Great Shield", believed = "in Red's discard" })
        assert.are.equal("Table check: Great Shield — in Red's discard", hint_writes[#hint_writes])
        assert.are.equal(1, _tts_mock.wait_time_pending(), "one clear is scheduled")
        assert.are.equal(UI_Engine.ATTENTION_HINT_SECONDS, _tts_mock.wait_time_seconds(1))
        assert.are.equal(10, UI_Engine.ATTENTION_HINT_SECONDS, "ruling M5-ctl-1: ~10 s")

        UI_Engine.update()
        assert.are.equal(
            "Table check: Great Shield — in Red's discard",
            hint_writes[#hint_writes],
            "a HUD repaint while it is live keeps the attention, not the phase hint"
        )

        _tts_mock.wait_time_step()
        assert.is_nil(State._attention_hint)
        assert.is_nil(
            hint_writes[#hint_writes]:find("Table check", 1, true),
            "after the pause the phase hint is repainted"
        )
        UI_Engine.update()
        assert.is_nil(hint_writes[#hint_writes]:find("Table check", 1, true))
    end)

    it("an OLDER attention's timer never clears a newer one's text", function()
        State.note_attention({ source = "A", card = "First" })
        assert.are.equal(1, _tts_mock.wait_time_pending(), "PRECONDITION: the first attention's clear is parked")
        -- A newer attention owns the line now (its own timer is not parked here).
        State._attention_hint = { text = "Table check: Newer", count = 2 }
        _tts_mock.wait_time_step()
        assert.are.equal("Table check: Newer", State._attention_hint.text, "a stale token leaves it alone")
    end)

    it("a decision give-up reads 'Engine check:'", function()
        State.note_decision_gave_up("mulligan", "auto_resolve_depth")
        assert.is_truthy(hint_writes[#hint_writes]:find("^Engine check: mulligan"))
    end)

    it("a timer from the PREVIOUS game does not touch the next", function()
        State.note_attention({ source = "A", card = "Old" })
        State._game_epoch = (State._game_epoch or 0) + 1
        State._attention_hint = { text = "kept", count = 1 }
        _tts_mock.wait_time_step()
        assert.are.equal("kept", State._attention_hint.text)
    end)
end)

-- =====================================================================
-- C. Class (a): the retry
-- =====================================================================
describe("S92 C: class (a) -- retry before giving up", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Engagement.reset()
        Combat.reset()
        Spells.reset()
        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return {}
        end
        Events.reset()
        EffectRegistry.reset()
        Actions.reset()
        _tts_mock.wait_time_defer(true)
    end)

    describe("Bridge.retry_physical", function()
        it("a miss then a hit raises nothing and stops trying", function()
            local tries, spent = 0, 0
            Bridge.retry_physical(function()
                tries = tries + 1
                return tries >= 2
            end, function()
                spent = spent + 1
            end)
            assert.are.equal(1, tries, "the first try is immediate")
            _tts_mock.wait_time_step()
            assert.are.equal(2, tries)
            assert.are.equal(0, _tts_mock.wait_time_pending(), "a hit schedules nothing more")
            assert.are.equal(0, spent)
        end)

        it("spends 1 + #RETRY_DELAYS tries, 1 s apart, then gives up exactly once", function()
            local tries, spent = 0, 0
            Bridge.retry_physical(function()
                tries = tries + 1
                return false
            end, function()
                spent = spent + 1
            end)
            assert.are.equal(1, _tts_mock.wait_time_seconds(1))
            _tts_mock.wait_time_step()
            assert.are.equal(1, _tts_mock.wait_time_seconds(1))
            _tts_mock.wait_time_step()
            assert.are.equal(3, tries)
            assert.are.equal(1, spent)
            assert.are.equal(0, _tts_mock.wait_time_pending())
        end)

        it("'skip' stops silently, and a throwing attempt counts as a miss", function()
            local spent = 0
            Bridge.retry_physical(function()
                return "skip"
            end, function()
                spent = spent + 1
            end)
            assert.are.equal(0, _tts_mock.wait_time_pending())
            assert.are.equal(0, spent)
            Bridge.retry_physical(function()
                error("stale")
            end, function()
                spent = spent + 1
            end)
            _tts_mock.wait_time_step()
            _tts_mock.wait_time_step()
            assert.are.equal(1, spent)
        end)

        it("a retry scheduled in one game never runs in the next", function()
            local tries = 0
            Bridge.retry_physical(function()
                tries = tries + 1
                return false
            end, function() end)
            State._game_epoch = (State._game_epoch or 0) + 1
            _tts_mock.wait_time_step()
            assert.are.equal(1, tries)
        end)
    end)

    describe("rows 1-3: the hand discard, driven through Spelleater", function()
        local lines

        local function bearer()
            local uid = State.add_test_unit({
                unit_id = "s92_spelleater",
                owner = "player1",
                max_health = 20,
                health = 10,
                position = { 0, 1, 0 },
                attachments = { "Spelleater Mask" },
            })
            State.players.player1.hand = { "Twin Flames", "Healing Light" }
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Actions.begin_activation(uid)
            return uid
        end

        before_each(function()
            lines = capture_prints()
        end)

        it("a card the hand zone has not re-read yet lands on the 2nd try: nothing is raised", function()
            local uid = bearer()
            local calls = 0
            Bridge.discard_hand_card_by_name = function()
                calls = calls + 1
                if calls == 1 then
                    return false, "not_found"
                end
                return true
            end
            local result
            Actions.use_spelleater(uid, "Twin Flames", function(r)
                result = r
            end)
            assert.is_true(result and result.valid, "the ability resolves at once; the mirror is async")
            assert.are.equal(1, calls)
            _tts_mock.wait_time_step()
            assert.are.equal(2, calls)
            assert.are.equal(0, State._attention_count)
            assert.are.equal(0, count_lines(lines, "by hand"))
        end)

        it("a spent retry prints a TRUE 'still in the hand bar' line and raises retry_failed once", function()
            local uid = bearer()
            local calls = 0
            Bridge.discard_hand_card_by_name = function()
                calls = calls + 1
                return false, "not_found"
            end
            Actions.use_spelleater(uid, "Twin Flames", function() end)
            _tts_mock.wait_time_step()
            _tts_mock.wait_time_step()
            assert.are.equal(3, calls)
            assert.are.equal(1, State._attention_count)
            local a = State._attention_last
            assert.are.same(
                { "Spelleater", "Twin Flames", "player1", "retry_failed" },
                { a.source, a.card, a.seat, a.class }
            )
            assert.is_truthy(a.believed:find("discard pile", 1, true))
            assert.are.equal(1, count_lines(lines, "[Spelleater] Twin Flames is still in Red's hand bar"))
        end)

        it("no readable hand zone (headless) is silent and not retried, as before", function()
            local uid = bearer()
            local calls = 0
            Bridge.discard_hand_card_by_name = function()
                calls = calls + 1
                return false, "no_table"
            end
            Actions.use_spelleater(uid, "Twin Flames", function() end)
            assert.are.equal(0, _tts_mock.wait_time_pending())
            assert.are.equal(1, calls)
            assert.are.equal(0, State._attention_count)
        end)

        it("the REAL helper answers 'no_table' in the mock world, so specs and the harness stay quiet", function()
            local moved, why = Bridge.discard_hand_card_by_name("player1", "Twin Flames")
            assert.is_false(moved)
            assert.are.equal("no_table", why)
        end)

        it("the REAL helper answers 'not_found' for a readable hand without the card", function()
            local saved = _G.Player
            _G.Player = setmetatable({}, {
                __index = function()
                    return {
                        getHandObjects = function()
                            return {}
                        end,
                    }
                end,
            })
            local moved, why = Bridge.discard_hand_card_by_name("player1", "Twin Flames")
            _G.Player = saved
            assert.is_false(moved)
            assert.are.equal("not_found", why)
        end)

        it("a THROW is a desync with an honest line, and is not retried", function()
            local uid = bearer()
            local calls = 0
            Bridge.discard_hand_card_by_name = function()
                calls = calls + 1
                error("stale userdata")
            end
            Actions.use_spelleater(uid, "Twin Flames", function() end)
            assert.are.equal(1, calls)
            assert.are.equal(0, _tts_mock.wait_time_pending() - (State._attention_hint and 1 or 0))
            assert.are.equal(1, State._attention_count)
            assert.are.equal("desync", State._attention_last.class)
            assert.are.equal(0, count_lines(lines, "still in your hand bar"), "the old line was false here")
            assert.are.equal(1, count_lines(lines, "[Spelleater] the physical discard of Twin Flames faulted"))
        end)

        it("Legacies._mirror_hand_discard hands the seat, card and source to the helper", function()
            local got = nil
            Bridge.discard_hand_card_with_retry = function(pk, name, src)
                got = { pk, name, src }
            end
            Legacies._mirror_hand_discard("player2", "Twin Flames", "Soul Tethering")
            assert.are.same({ "player2", "Twin Flames", "Soul Tethering" }, got)
        end)

        it("Chaotic Bargain, Demand Confession and the four legacies route through the helper", function()
            local spells = read_file("lua/effects/spells.lua")
            assert.is_truthy(
                spells:find(
                    'Bridge.discard_hand_card_with_retry(player_key, card_to_discard, "Chaotic Bargain")',
                    1,
                    true
                )
            )
            local pack = read_file("lua/effects/pack_spells_b.lua")
            assert.is_truthy(pack:find('Bridge.discard_hand_card_with_retry(opp, name, "Demand Confession")', 1, true))
            local leg = read_file("lua/effects/legacies.lua")
            local _, n = leg:gsub("Legacies%._mirror_hand_discard%(player_key", "")
            assert.are.equal(4, n)
            local _, bare = leg:gsub("\n%s*Bridge%.discard_hand_card_by_name%(player_key", "")
            assert.are.equal(1, bare, "only the helper's own fallback arm calls the bare mirror")
        end)
    end)

    describe("row 11: the relic display claim re-reads the binding", function()
        local attached

        before_each(function()
            State.init()
            attached = {}
            State.add_test_unit({ unit_id = "s92_claimer", owner = "player1", position = { 0, 1, 0 } })
            State.relic_display = { "S92 Relic" }
            State.relic_display_guids = {}
            State.relic_deck = {}
            _G.CARD_DB["S92 Relic"] = { card_type = "relic", name = "S92 Relic", skills = {} }
            Endgame.can_claim_relic = function()
                return { valid = true }
            end
            Bridge.attach_relic_to_unit = function(guid, uid)
                table.insert(attached, { guid, uid })
            end
        end)

        after_each(function()
            _G.CARD_DB["S92 Relic"] = nil
        end)

        it("binds the card once the in-flight refill writes its GUID: nothing raised", function()
            local ok = Endgame.claim_relic("s92_claimer", "h1", { type = "display", relic_name = "S92 Relic" })
            assert.is_true(ok)
            assert.are.same({}, attached, "no GUID yet: nothing to dock")
            State.relic_display_guids["S92 Relic"] = "s92_relic_guid" -- the refill callback lands
            _tts_mock.wait_time_step()
            assert.are.same({ { "s92_relic_guid", "s92_claimer" } }, attached)
            assert.is_nil(State.relic_display_guids["S92 Relic"], "taken, like the bound arm")
            assert.are.equal(0, State._attention_count)
        end)

        it("spent retries print the by-hand line and raise retry_failed", function()
            local lines = capture_prints()
            Endgame.claim_relic("s92_claimer", "h1", { type = "display", relic_name = "S92 Relic" })
            _tts_mock.wait_time_step()
            _tts_mock.wait_time_step()
            assert.are.equal(1, count_lines(lines, "Move it under the unit by hand"))
            assert.are.equal(1, State._attention_count)
            assert.are.equal("retry_failed", State._attention_last.class)
            assert.are.equal("S92 Relic", State._attention_last.card)
        end)
    end)
end)

-- =====================================================================
-- D. Class (a'): the by-name hand primitive
-- =====================================================================
describe("S92 D: class (a') -- Bridge.move_attachment_card_to_hand", function()
    local objects, by_guid

    ---A loose physical card with a fixed position; records where it was sent.
    local function card(guid, name, x, z)
        local o = { tag = "Card", sent_to = nil }
        o.getPosition = function()
            return { x = x, y = 1, z = z }
        end
        o.getGUID = function()
            return guid
        end
        o.getName = function()
            return name
        end
        o.getData = function()
            return {}
        end
        o.setLock = function() end
        o.setRotation = function() end
        o.setPositionSmooth = function(p)
            o.sent_to = p
        end
        o.setPosition = function() end
        by_guid[guid] = o
        table.insert(objects, o)
        return o
    end

    before_each(function()
        State.init()
        objects, by_guid = {}, {}
        _G.getAllObjects = function()
            return objects
        end
        _G.getObjectFromGUID = function(g)
            return by_guid[g]
        end
        local zone = {
            getPosition = function()
                return { x = 0, y = 1, z = -30 }
            end,
        }
        by_guid["s92_hz1"] = zone
        by_guid["s92_hz2"] = {
            getPosition = function()
                return { x = 0, y = 1, z = 30 }
            end,
        }
        Bridge._hand_zone_guids = { player1 = "s92_hz1", player2 = "s92_hz2" }
    end)

    local ANCHOR = { x = 5, y = 1, z = -19.5 }

    it("🔴 never takes an EXCLUDED same-name decoy at the anchor", function()
        local decoy = card("keep", "S92 Charm", 5, -17)
        local loose = card("loose", "S92 Charm", 5, -17)
        local moved, g = Bridge.move_attachment_card_to_hand("player1", "S92 Charm", ANCHOR, nil, { keep = true })
        assert.is_true(moved)
        assert.are.equal("loose", g)
        assert.is_nil(decoy.sent_to, "the replacement's kept copy stays docked")
        assert.is_table(loose.sent_to)
    end)

    it("without the exclusion the decoy IS what the scan finds (the exclusion is the gate)", function()
        local decoy = card("keep", "S92 Charm", 5, -17)
        card("loose", "S92 Charm", 5, -17)
        local _, g = Bridge.move_attachment_card_to_hand("player1", "S92 Charm", ANCHOR, nil, nil)
        assert.are.equal("keep", g)
        assert.is_table(decoy.sent_to)
    end)

    it("accepts the exclusion as a LIST as well as a set", function()
        card("keep", "S92 Charm", 5, -17)
        card("loose", "S92 Charm", 5, -17)
        local _, g = Bridge.move_attachment_card_to_hand("player1", "S92 Charm", ANCHOR, nil, { "keep" })
        assert.are.equal("loose", g)
    end)

    it("uses the discard sibling's box: a neighbour's dock 2.5 in x away never matches", function()
        card("neighbour", "S92 Charm", 7.5, -17)
        local moved = Bridge.move_attachment_card_to_hand("player1", "S92 Charm", ANCHOR, nil, nil)
        assert.is_false(moved)
        assert.are.equal(1.2, Bridge.ATTACH_SCAN_TOL_X)
        assert.are.equal(5.0, Bridge.ATTACH_SCAN_TOL_Z)
    end)

    it("a bound GUID goes through Bridge.move_card_to_hand and scans nothing", function()
        local hits = {}
        Bridge.move_card_to_hand = function(pk, g)
            table.insert(hits, { pk, g })
            return true
        end
        local other = card("other", "S92 Charm", 5, -17)
        local moved, g = Bridge.move_attachment_card_to_hand("player1", "S92 Charm", ANCHOR, "bound_g", nil)
        assert.is_true(moved)
        assert.are.equal("bound_g", g)
        assert.are.same({ { "player1", "bound_g" } }, hits)
        assert.is_nil(other.sent_to)
    end)

    it("Spells._replacement_kit_guids names the unit's card and every bound kit card", function()
        State.add_test_unit({ unit_id = "s92_r", owner = "player1", attachments = { "A", "B" } })
        State.units.s92_r.card_guid = "r_card"
        State.units.s92_r.attachment_guids = { "a_g", "" }
        local set = Spells._replacement_kit_guids("s92_r", { extra = true })
        assert.are.same({ r_card = true, a_g = true, extra = true }, set)
    end)

    describe("driven through Decree of Valcaris and Demanifest", function()
        local ITEM = "S92 Charm"
        local ALLY_CARD = "Arcane Sentinel"
        local ONE_SLOT_CARD = "Disgraced Kinship"
        local lines

        local function make_unit(uid, owner, opts)
            opts = opts or {}
            State.units[uid] = {
                guid = "guid_" .. uid,
                card_name = opts.card_name or ALLY_CARD,
                owner = owner,
                position = opts.position or { 0, 1, 0 },
                exhausted = false,
                health = 20,
                max_health = 20,
                conditions = {},
                attachments = {},
                attachment_guids = {},
                deployed_this_round = false,
                stats = { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 20 },
                skills = opts.skills or {},
            }
            return uid
        end

        local function cast(name, targets, also_in_hand)
            State.players.player1.hand = { name }
            for _, c in ipairs(also_in_hand or {}) do
                table.insert(State.players.player1.hand, c)
            end
            local res = Spells.play_spell("player1", name, targets)
            assert.is_true(res ~= nil and res.valid == true, "PRECONDITION: the cast of " .. name .. " was accepted")
        end

        before_each(function()
            Events.reset()
            EffectRegistry.reset()
            Terrain.reset()
            Engagement.reset()
            Combat.reset()
            Actions.reset()
            Spells.reset()
            SpellsSwift.reset()
            APSkills.reset()
            Legacies.reset()
            State._decision_auto_resolver = nil
            State._on_pending_decision = nil
            State.current_phase = "action"
            State.initiative = "player1"
            State.active_player = "player1"
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            State.players.player1.echo = 30
            State.players.player2.echo = 30
            Bridge._deck_guids = { player1 = nil, player2 = nil }
            Bridge._deck_objects = {}
            Bridge._in_flight_take_guids = {}
            Bridge._pending_spell_drop = nil
            Bridge._unit_buttons = {}
            Bridge.show_spell_target_buttons = function() end
            Bridge.show_attack_target_buttons = function() end
            Bridge.clear_unit_buttons = function() end
            Bridge.move_card_to_hand = function()
                return true
            end
            Bridge.return_relic_to_deck = function() end
            Bridge.move_card_to_attachment_slot = function()
                return true
            end
            Bridge.return_standee_to_origin = function() end
            _G.CARD_DB[ITEM] = { card_type = "attachment", name = ITEM, rank = "basic", echo_cost = 1, skills = {} }
            lines = capture_prints()
            make_unit("s92_caster", "player1")
            Engagement.update()
            Actions.begin_activation("s92_caster")
        end)

        after_each(function()
            _G.CARD_DB[ITEM] = nil
            State._decision_auto_resolver = nil
            State._on_pending_decision = nil
        end)

        it("🔴 Decree: the refused UNBOUND copy goes to the hand, the replacement's kept copy stays", function()
            local ally = make_unit("s92_ally", "player1", {
                position = { 10, 1, 0 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            State.units[ally].card_guid = "s92_ally_card"
            card("s92_ally_card", ALLY_CARD, 5, -19.5) -- the dock anchor
            assert.is_true(EffectRegistry.equip_attachment(ally, ITEM, "keep"), "PRECONDITION")
            assert.is_true(EffectRegistry.equip_attachment(ally, ITEM), "PRECONDITION: an unbound second copy")
            -- Both cards are docked under the ally's card; the bound one is
            -- FIRST in table order, so a scan without the exclusion takes it.
            local kept = card("keep", ITEM, 5, -17)
            local loose = card("s92_loose", ITEM, 5, -16)

            cast("Decree of Valcaris", { ally, ONE_SLOT_CARD }, { ONE_SLOT_CARD })

            local new_id = nil
            for uid, u in pairs(State.units) do
                if u.card_name == ONE_SLOT_CARD then
                    new_id = uid
                end
            end
            assert.is_string(new_id, "PRECONDITION: the replacement was deployed")
            assert.are.same({ ITEM }, State.units[new_id].attachments, "PRECONDITION: one copy kept")
            assert.are.equal("keep", EffectRegistry.attachment_guid(State.units[new_id], 1), "the BOUND one")
            assert.is_nil(kept.sent_to, "the replacement's copy is never pulled off its dock")
            assert.is_table(loose.sent_to, "the refused unbound copy went to the hand")
            assert.are.equal(-30, loose.sent_to.z, "to player1's hand zone")
            assert.are.equal(0, count_lines(lines, "by hand"), table.concat(lines, " | "))
            assert.are.equal(0, State._attention_count)
        end)

        it("Decree: nothing at the dock -> the by-hand line and a desync", function()
            local ally = make_unit("s92_ally", "player1", {
                position = { 10, 1, 0 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            State.units[ally].card_guid = "s92_ally_card"
            card("s92_ally_card", ALLY_CARD, 5, -19.5)
            EffectRegistry.equip_attachment(ally, ITEM, "keep")
            EffectRegistry.equip_attachment(ally, ITEM)
            card("keep", ITEM, 5, -17) -- only the excluded copy is there

            cast("Decree of Valcaris", { ally, ONE_SLOT_CARD }, { ONE_SLOT_CARD })

            assert.are.equal(1, count_lines(lines, "Move it to the hand by hand"), table.concat(lines, " | "))
            assert.are.equal(1, State._attention_count)
            assert.are.same(
                { "Decree of Valcaris", ITEM, "desync" },
                { State._attention_last.source, State._attention_last.card, State._attention_last.class }
            )
        end)

        it("Demanifest: two UNBOUND same-name copies both reach the owner's hand (moved GUIDs excluded)", function()
            local target = make_unit("s92_target", "player2", {
                position = { 10, 1, 0 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            State.units[target].card_guid = "s92_target_card"
            card("s92_target_card", ALLY_CARD, 5, 19.5)
            EffectRegistry.equip_attachment(target, ITEM)
            EffectRegistry.equip_attachment(target, ITEM)
            local c1 = card("s92_c1", ITEM, 5, 17)
            local c2 = card("s92_c2", ITEM, 5, 16)
            State.players.player2.hand = {}

            cast("Demanifest", { target })

            assert.is_table(c1.sent_to)
            assert.is_table(c2.sent_to, "the second copy: the first, still at the dock mid-move, is excluded")
            assert.are.equal(30, c2.sent_to.z, "to the OWNER's (player2's) hand zone")
            assert.are.equal(0, count_lines(lines, "by hand"), table.concat(lines, " | "))
            assert.are.equal(0, State._attention_count)
        end)
    end)
end)

-- =====================================================================
-- E. Class (b): the desyncs
-- =====================================================================
describe("S92 E: class (b) -- raise desync, no auto-repair", function()
    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
    end)

    it("a relic carrier leaving play with no card GUID raises desync naming the relic", function()
        local saved_bridge = _G.Bridge
        local lines = capture_prints()
        _G.Bridge = {
            return_relic_to_deck = function() end,
            move_attachment_card_to_discard = function()
                return true
            end,
        }
        State.add_test_unit({
            unit_id = "u1",
            owner = "player1",
            health = 0,
            position = { 4, 1, 6 },
            attachments = { "Great Shield", "Boots of Celerity" },
        })
        State.units.u1.attachment_guids = { "shield_guid", "" }
        State.units.u1.relic_card_guid = nil

        Combat.process_defeat("u1", "killer")
        _G.Bridge = saved_bridge

        assert.are.equal(1, count_lines(lines, "Return it to the deck by hand"), table.concat(lines, " | "))
        local hit = nil
        for _, a in ipairs(State._attention_log) do
            if a.source == "Relic return" then
                hit = a
            end
        end
        assert.is_table(hit, "a Relic return attention was raised")
        assert.are.equal("desync", hit.class)
        assert.are.equal("Boots of Celerity", hit.card)
        assert.is_truthy(hit.believed:find("relic deck", 1, true))
    end)

    it("Bridge.return_relic_to_deck with a dead GUID raises desync", function()
        _G.getObjectFromGUID = function()
            return nil
        end
        capture_prints()
        Bridge.return_relic_to_deck("dead_relic_guid")
        assert.are.equal(1, State._attention_count)
        assert.are.same(
            { "Relic return", "dead_relic_guid", "desync" },
            { State._attention_last.source, State._attention_last.card, State._attention_last.class }
        )
    end)

    it("an incomplete swap rollback raises desync naming the lost attachments", function()
        local saved_bridge = _G.Bridge
        local saved_equip = EffectRegistry.equip_attachment
        local lines = capture_prints()
        _G.CARD_DB["S92Unit"] = { card_type = "unit", echo_cost = 1, rank = "basic", name = "S92Unit" }
        _G.CARD_DB["S92ItemA"] = { card_type = "attachment", echo_cost = 1, name = "S92ItemA" }
        _G.CARD_DB["S92ItemB"] = { card_type = "attachment", echo_cost = 1, name = "S92ItemB" }
        _G.Bridge = setmetatable({
            get_base_radius = function()
                return 0
            end,
            within_rim = function(a, b, r)
                local ua, ub = State.units[a], State.units[b]
                return Movement.to_inches(Movement.distance(ua.position, ub.position)) <= r + 0.001
            end,
        }, {
            __index = function()
                return function() end
            end,
        })
        State.current_phase = "deploy"
        State.deploy_state = {
            active_deployer = "player1",
            sub_phase = "item_equip",
            staged = { player1 = {}, player2 = {} },
            done = { player1 = false, player2 = false },
            swapped = { player1 = {}, player2 = {} },
        }
        local a = State.add_test_unit({
            unit_id = "s92_a",
            owner = "player1",
            card_name = "S92Unit",
            position = { 0, 1, 0 },
            attachments = { "S92ItemA" },
        })
        local b = State.add_test_unit({
            unit_id = "s92_b",
            owner = "player1",
            card_name = "S92Unit",
            position = { 0.5, 1, 0 },
            attachments = { "S92ItemB" },
        })
        local calls = 0
        EffectRegistry.equip_attachment = function(uid, name, ...)
            calls = calls + 1
            if calls >= 2 then
                return false, "slot full"
            end
            return saved_equip(uid, name, ...)
        end

        Phases._deploy_swap_execute("player1", a, b)
        EffectRegistry.equip_attachment = saved_equip
        _G.Bridge = saved_bridge
        _G.CARD_DB["S92Unit"], _G.CARD_DB["S92ItemA"], _G.CARD_DB["S92ItemB"] = nil, nil, nil

        assert.are.equal(1, count_lines(lines, "ROLLBACK INCOMPLETE"), table.concat(lines, " | "))
        local hit = nil
        for _, x in ipairs(State._attention_log) do
            if x.source == "Swap rollback" then
                hit = x
            end
        end
        assert.is_table(hit)
        assert.are.equal("desync", hit.class)
        -- S92 fix round: `card` is a CARD NAME; the detail is in `believed`,
        -- and a lost item reads differently from a stuck one.
        assert.is_truthy(hit.card == "S92ItemA" or hit.card == "S92ItemB", tostring(hit.card))
        assert.is_truthy(hit.believed:find("on no unit (was ", 1, true), hit.believed)
    end)
end)

-- =====================================================================
-- F. The census fence
-- =====================================================================
describe("S92 F: every by-hand chat line raises the attention signal", function()
    -- Lines that SAY "by hand" / "manually" but are not repair instructions.
    local EXEMPT = {
        -- The husk-abort lines (combat.lua, Everlasting Heart): an engine
        -- resource gate with State consistent; they tell the player NOT to act.
        "Do NOT move this card by hand",
        -- The second line of that same legacies sentence.
        "free one. Do NOT move this card by hand",
        -- S95: the About text. It describes the modes the engine does not
        -- drive, which are played by hand; it asks no one to repair state.
        "Precon and Intro) always play by hand",
        -- S95 B2: the manual-play hand-over chat line and its confirm. They
        -- describe manual play; they ask no one to repair engine state.
        "this game continues by hand from round",
        "End Round now work by hand",
        "you continue by hand from round",
        -- S155: the agent view's NOISE filter strings (lines it drops from the agent's events), not chat lines.
        '"per page; click More",',
        '"could not be moved to",',
        '"move it by hand",',
    }
    -- Files outside the production game: the in-TTS test runner, generated
    -- data, and the bot (another stage owns it; it prints no such line today).
    local SKIP_FILES = {
        ["test_harness.lua"] = "the in-TTS scenario runner, not the game",
        ["card_id_map.lua"] = "generated",
        ["bot.lua"] = "owned by another stage; has no by-hand chat line (measured S92)",
    }
    local WINDOW = 40

    local function files()
        local order = read_file("lua/_build_order.txt")
        local out = {}
        for line in order:gmatch("[^\r\n]+") do
            line = line:gsub("%s+$", "")
            if line ~= "" then
                local base = line:match("([^/]+)$")
                if not SKIP_FILES[base] then
                    table.insert(out, "lua/" .. line)
                end
            end
        end
        return out
    end

    ---A file as lines, plus the set of LOCAL helpers whose body (the next 15
    ---lines) makes a code `State.note_attention(` call -- the fence resolves a
    ---call to such a helper to the real raise, so a helper made inert goes red.
    local function load(path)
        local lines = {}
        for line in (read_file(path) .. "\n"):gmatch("([^\n]*)\n") do
            table.insert(lines, line)
        end
        local function code(l)
            return not l:match("^%s*%-%-")
        end
        local helpers = {}
        for i, l in ipairs(lines) do
            local name = code(l) and l:match("local%s+function%s+([%w_]+)%s*%(")
            if name then
                for j = i + 1, math.min(#lines, i + 15) do
                    if code(lines[j]) and lines[j]:find("State.note_attention(", 1, true) then
                        helpers[name] = i
                        break
                    end
                end
            end
        end
        return lines, helpers, code
    end

    ---Line `i` joined with its continuation, string concatenation removed, so
    ---"... by " .. "hand." still reads "by hand".
    local function joined(lines, i)
        local s = lines[i] .. " " .. (lines[i + 1] or "")
        return (s:gsub('"%s*%.%.%s*"', ""))
    end

    local function says_repair(lines, i, code)
        if not code(lines[i]) then
            return false
        end
        local j = joined(lines, i):lower()
        return j:find("by hand", 1, true) ~= nil or j:find("manually", 1, true) ~= nil
    end

    it("finds the census (the scan is not vacuous)", function()
        local n = 0
        for _, path in ipairs(files()) do
            local lines, _, code = load(path)
            for i = 1, #lines do
                if says_repair(lines, i, code) then
                    n = n + 1
                end
            end
        end
        assert.is_true(n >= 16, "the census shrank to " .. n .. " lines -- did the scan break?")
    end)

    it("catches a 'by hand' split across a concatenation, and 'Manually' in any case", function()
        local lines = { 'x("move it by "', '    .. "hand.")', 'y("Move It MANUALLY")' }
        local code = function()
            return true
        end
        assert.is_true(says_repair(lines, 1, code))
        assert.is_true(says_repair(lines, 3, code))
    end)

    it("each one sits within " .. WINDOW .. " lines of a CODE attention call, or is exempt", function()
        local orphans = {}
        for _, path in ipairs(files()) do
            local lines, helpers, code = load(path)
            for i = 1, #lines do
                if says_repair(lines, i, code) then
                    local exempt = false
                    for _, e in ipairs(EXEMPT) do
                        if joined(lines, i):find(e, 1, true) then
                            exempt = true
                        end
                    end
                    local near = false
                    for j = math.max(1, i - WINDOW), math.min(#lines, i + WINDOW) do
                        local l = lines[j]
                        if code(l) then
                            -- note_decision_gave_up raises the signal itself
                            -- (class gave_up): the two re-raise lines.
                            if
                                l:find("State.note_attention(", 1, true)
                                or l:find("State.note_decision_gave_up(", 1, true)
                            then
                                near = true
                            else
                                for name, def_line in pairs(helpers) do
                                    if j ~= def_line and l:find(name .. "(", 1, true) then
                                        near = true
                                    end
                                end
                            end
                        end
                        if near then
                            break
                        end
                    end
                    if not exempt and not near then
                        table.insert(orphans, path .. ":" .. i .. ": " .. lines[i]:gsub("^%s+", ""))
                    end
                end
            end
        end
        assert.are.same({}, orphans)
    end)
end)
