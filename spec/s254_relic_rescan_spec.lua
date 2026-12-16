-- S254: the relic display scan is tried again after it gives up (owner, 2026-12-16).
--
-- Seen once in thirteen starts (2026-12-13): the setup scan found 2 of the 4 display cards and gave up, so display
-- claims moved no card for the whole game. The cause is not known. A game hit by it now scans again: once some
-- seconds later, and once more when the first end phase opens, before any claim. The table stops being the
-- authority once a relic has left the display or the deck, so the retry is dropped from then on.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("movement")
require("geometry")
require("engagement")
require("phases")
require("bridge")
require("endgame")
require("ui")
require("setup")

local function source(path)
    local f = assert(io.open(path, "r"))
    local text = f:read("*a")
    f:close()
    return text
end

describe("S254 a relic display scan that gave up is tried again", function()
    local scans, answer

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.relic_display = { "A", "B", "C", "D" }
        State.relic_deck = { "E", "F", "G" }
        scans = {}
        answer = 4
        rawset(Bridge, "discover_relic_display", function(sync)
            scans[#scans + 1] = sync
            return answer
        end)
        Setup._relic_rescan_owed = nil
    end)

    after_each(function()
        Setup._relic_rescan_owed = nil
        _tts_mock.restore()
    end)

    it("A1: with no scan owed, nothing is scanned", function()
        assert.is_false(Setup.retry_relic_display_scan())
        assert.are.equal(0, #scans)
    end)

    it("A2: an owed scan that finds all four syncs from the table and is owed no longer", function()
        Setup.note_relic_scan_gave_up()
        assert.are.equal(7, Setup._relic_rescan_owed)
        assert.is_true(Setup.retry_relic_display_scan())
        assert.are.same({ true }, scans)
        assert.is_nil(Setup._relic_rescan_owed)
        assert.is_false(Setup.retry_relic_display_scan())
        assert.are.equal(1, #scans)
    end)

    it("A3: an owed scan that is still short stays owed", function()
        Setup.note_relic_scan_gave_up()
        answer = 2
        assert.is_false(Setup.retry_relic_display_scan())
        assert.are.equal(7, Setup._relic_rescan_owed)
        answer = 5
        assert.is_false(Setup.retry_relic_display_scan())
        assert.are.equal(7, Setup._relic_rescan_owed)
    end)

    it("A4: once a relic has left the deck the table is not read again", function()
        Setup.note_relic_scan_gave_up()
        table.remove(State.relic_deck)
        assert.is_false(Setup.retry_relic_display_scan())
        assert.are.equal(0, #scans)
        assert.is_nil(Setup._relic_rescan_owed)
    end)

    it("A5: the end phase tries the owed scan before it looks for claims", function()
        local order = {}
        rawset(Setup, "retry_relic_display_scan", function()
            order[#order + 1] = "retry"
            return false
        end)
        rawset(Endgame, "get_active_husks", function()
            order[#order + 1] = "husks"
            return {}
        end)
        rawset(Endgame, "check_win_conditions", function()
            return nil
        end)
        local done = false
        Endgame.process_end_phase(function()
            done = true
        end)
        assert.is_true(done)
        assert.are.same({ "retry", "husks" }, order)
    end)

    it("A6: the give-up branch records the debt and books one later try", function()
        local text = source("lua/setup.lua")
        local a = assert(text:find("Relic display scan gave up after", 1, true))
        local b = assert(text:find("Re-guarded on every re-arm", a, true))
        local branch = text:sub(a, b)
        assert.is_truthy(branch:find("Setup.note_relic_scan_gave_up()", 1, true))
        assert.is_truthy(branch:find("RELIC_LATE_RETRY_FRAMES", 1, true))
        assert.is_truthy(branch:find("Setup.retry_relic_display_scan", 1, true))
    end)
end)
