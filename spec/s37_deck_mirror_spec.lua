-- S37 / CA-44 part 3: the three deck tutors S36 could not close, and the two
-- physical primitives they needed.
--
-- S36 fixed `convoke`, `hunters_sense`, `rippling_potential` and `duplicate`.
-- The remaining three are each a DIFFERENT shape, and none was a drop-in:
--
--   rewrite_destiny  a logical REORDER of the top two with no physical mirror
--                    at all -- needs Bridge.swap_deck_top_two and
--                    Bridge.move_deck_second_to_bottom, neither of which existed.
--   echo_of_sarstan  the same deck->hand take as Convoke, but it CASTS the card
--                    on the next line -- so the take has to COMPLETE first,
--                    which needs Phases.mirror_deck_takes_to_hand to report.
--   call_to_arms     one trailing shuffle serving three different situations
--                    (equipped / to hand / nothing found), each needing a
--                    different one.
--
-- 🔴 THE TRAP THIS FILE EXISTS TO AVOID, restated from spec/s36_deck_mirror_-
-- spec.lua because it is the whole reason CA-44 survived all of Stage 2. A spec
-- written against a BARE mock deck proves nothing while passing:
-- _resync_logical_deck_from_physical bails at bridge.lua:2087-2092 when
-- ContainedObjects is missing or empty ("happens in unit tests with bare mock
-- decks"), Bridge.shuffle_deck silently degrades to the logical-only
-- Phases._shuffle_deck, and the divergence under test cannot arise. The fixture
-- below is therefore load-bearing, and the FIRST FOUR TESTS in this file assert
-- the fixture itself is honest -- one per physical mechanism the rest of the
-- file depends on.
--
-- The fixture is FILE-LOCAL, not promoted into spec/tts_mock.lua, for the reason
-- S36 gave: it must not be able to change the behaviour of the other ~5,400
-- tests. It extends S36's with the three things this work needs and that one
-- lacks: putObject, getLock/setLock, and a takeObject that honours a `guid`
-- match against row 2.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("terrain")
require("phases")
-- S40: Hammerhaft's Heritage is the on_item_equipped draw CA-46 was found by.
require("effects.legacies")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S37 CA-44: the physical primitives and the last three tutors", function()
    local deck
    local saved_resolve
    local saved_get_guid
    local shuffles = 0
    local deck_y = 2
    local deferred = {}
    local deferred_merges = false
    local deferred_callbacks = false
    local parked_callbacks = {}

    ---🔴 S39 / CA-41 — THE TWO THINGS THIS FIXTURE COULD NOT MODEL AT ALL.
    ---
    ---CA-41 is about a card moving between the deck box and a unit's DOCK, and
    ---until S39 neither half of that could even be expressed here:
    ---
    --- * `putObject` below silently ignored any card it had not itself handed
    ---   out (the `taken_rows` lookup), so a docked attachment coming home was
    ---   dropped on the floor and every dock->deck assertion would have measured
    ---   nothing;
    --- * this file never stubbed `getObjectFromGUID`, so `tts_mock`'s default
    ---   answered EVERY guid with a fresh throwaway object -- the exact trap
    ---   `spec/bridge_spec.lua:3798-3806` installs a strict stub to defend
    ---   against. A test could "resolve" a docked card that does not exist and
    ---   assert happily about the wrapper it got.
    ---
    ---`world` is the registry that closes both: an object exists on the table
    ---only if something put it there. Unknown guids FALL THROUGH to the mock's
    ---default, deliberately -- the hand-zone lookups the Call to Arms and Echo
    ---tests already depend on run through it, and tightening that is a different
    ---change from this one.
    ---@type table<string, table>
    local world = {}
    ---guid -> the card name that guid names, so a foreign `putObject` can build
    ---a real ContainedObjects row instead of an anonymous one.
    ---@type table<string, string>
    local card_rows = {}

    ---A free card resting on the table, resolvable by GUID and recording every
    ---physical call made on it: what a DOCKED attachment is.
    ---@param guid string
    ---@param name string
    ---@return table
    local function table_card(guid, name)
        local calls = {}
        local obj = _tts_mock.make_object({
            guid = guid,
            type = "Card",
            setLock = function(v)
                table.insert(calls, { name = "setLock", arg = v })
            end,
            setPosition = function(p)
                table.insert(calls, { name = "setPosition", arg = p })
            end,
            setPositionSmooth = function(p)
                table.insert(calls, { name = "setPositionSmooth", arg = p })
            end,
            setRotation = function(r)
                table.insert(calls, { name = "setRotation", arg = r })
            end,
        })
        obj._calls = calls
        card_rows[guid] = name
        world[guid] = obj
        return obj
    end

    ---@param obj table a table_card
    ---@param call_name string
    ---@return boolean
    local function made_call(obj, call_name)
        for _, c in ipairs(obj._calls or {}) do
            if c.name == call_name then
                return true
            end
        end
        return false
    end

    ---Fire the takeObject callbacks TTS parked for a later frame.
    local function fire_parked_callbacks()
        local cbs = parked_callbacks
        parked_callbacks = {}
        for _, fn in ipairs(cbs) do
            fn()
        end
    end

    ---Land the parked drop-below merges. `reversed` models the race the other
    ---way round: two cards in flight below the deck have no guaranteed landing
    ---order, and Rewrite Destiny's printed text ("place any number of them on
    ---the bottom of your deck") fixes none, so BOTH orders are legal outcomes
    ---and the engine must stay consistent with whichever one happens.
    local function settle_merges(reversed)
        local rows = deferred
        deferred = {}
        if reversed then
            local flipped = {}
            for i = #rows, 1, -1 do
                table.insert(flipped, rows[i])
            end
            rows = flipped
        end
        local data = deck.getData()
        for _, row in ipairs(rows) do
            table.insert(data.ContainedObjects, row)
        end
    end

    ---A deck object shaped like a REAL TTS Deck rather than a bare mock.
    ---
    ---Every mechanism below is modelled on a LIVE-VERIFIED behaviour recorded in
    ---bridge.lua's own doc blocks, not invented:
    ---
    --- * a card dropped BELOW the deck is merged back by TTS physics at the
    ---   BOTTOM (bridge.lua:2143-2156, the 2026-08-04 probe);
    --- * `deck.putObject(card)` with the card staged ABOVE inserts at the TOP
    ---   (bridge.lua:2494-2500, the same probe);
    --- * a LOCKED deck refuses both SILENTLY -- no throw, no error -- leaving
    ---   the card loose on the table (bridge.lua:2236-2245, live-discovered
    ---   2026-08-05). Modelled so a lock-guard test can prove the GUARD is what
    ---   stopped the operation, rather than passing because nothing happened.
    ---
    ---The shared mock's takeObject ignores its parameters and never fires the
    ---callback (spec/tts_mock.lua:116-118), so any engine path that completes
    ---inside that callback would never complete here.
    ---@param names string[]
    local function physical_deck(names)
        local contained = {}
        local taken_rows = {}
        local locked = false
        for i, n in ipairs(names) do
            local row = { Nickname = n, GUID = string.format("dkc%03d", i) }
            table.insert(contained, row)
        end
        -- 🔴 THE DROP-BELOW MERGE IS ASYNCHRONOUS IN REAL TTS -- it is physics,
        -- not script -- and a fixture that merges inline cannot see any bug that
        -- lives in the gap. Default stays inline, because every other test in
        -- this file is written against it; `deferred_merges` is the opt-in that
        -- lets the both_bottom tests model what actually ships, including the
        -- two cards landing in the OTHER order.
        deferred = {}
        deferred_merges = false
        deferred_callbacks = false
        parked_callbacks = {}
        return _tts_mock.make_object({
            guid = "deck_player1",
            type = "Deck",
            _contained_objects = contained,
            getPosition = function()
                return { x = 0, y = deck_y, z = 0 }
            end,
            getLock = function()
                return locked
            end,
            setLock = function(v)
                locked = v and true or false
            end,
            shuffle = function()
                -- A REAL reorder. A no-op shuffle would let an order-agreement
                -- assertion pass by accident.
                shuffles = shuffles + 1
                local first = table.remove(contained, 1)
                table.insert(contained, first)
            end,
            takeObject = function(params)
                params = params or {}
                local idx
                if params.guid then
                    for i, c in ipairs(contained) do
                        if c.GUID == params.guid then
                            idx = i
                            break
                        end
                    end
                elseif params.top and #contained > 0 then
                    idx = 1
                end
                if not idx then
                    return nil
                end
                local row = table.remove(contained, idx)
                taken_rows[row.GUID] = row
                -- S39: the spawned card joins the world, so anything holding
                -- its GUID resolves the SAME object rather than a fabrication.
                local card = table_card(row.GUID, row.Nickname)
                local pos = params.position
                -- 🔴 S39: THE MERGE IS POSITIONAL IN BOTH AXES, and this used
                -- to test the Y ONLY. TTS physics merges a card dropped ON the
                -- deck; a card taken to a dock two feet away is simply a card
                -- on the table. Every earlier caller drops at the deck's own
                -- x/z (Bridge.move_deck_top_to_bottom passes `{ ctx.x, ctx.y -
                -- 1.5, ctx.z }`), so this is invisible to them -- but a
                -- deck->DOCK take lands at the unit, below the deck's y, and
                -- the old test bounced it straight back into the deck box
                -- while the engine believed it had left.
                local below = pos
                    and pos.y
                    and pos.y < deck_y
                    and math.abs((pos.x or 0)) < 1.0
                    and math.abs((pos.z or 0)) < 1.0
                if below and not locked then
                    -- TTS physics merges a card dropped below the deck back in
                    -- at the BOTTOM. This is the whole mechanism
                    -- Bridge.move_deck_top_to_bottom rests on.
                    taken_rows[row.GUID] = nil
                    if deferred_merges then
                        table.insert(deferred, row)
                    else
                        table.insert(contained, row)
                    end
                end
                if deferred_callbacks and params.callback_function then
                    -- Real TTS fires callback_function on a LATER FRAME. Parking
                    -- it is the only way a spec can see anything that goes wrong
                    -- between the call and the callback.
                    table.insert(parked_callbacks, function()
                        params.callback_function(card)
                    end)
                    return card
                end
                if params.callback_function then
                    params.callback_function(card)
                end
                return card
            end,
            putObject = function(card)
                if locked then
                    return
                end
                local guid = card and card.getGUID and card.getGUID() or nil
                if not guid then
                    return
                end
                local row = taken_rows[guid]
                if row then
                    taken_rows[guid] = nil
                else
                    -- 🔴 S39: A CARD THIS DECK NEVER HANDED OUT. Before CA-41
                    -- the fixture returned here, which made the whole
                    -- dock->deck direction silently untestable: a docked
                    -- attachment coming home is precisely a foreign card. TTS
                    -- merges it like any other.
                    row = { Nickname = card_rows[guid] or "?", GUID = guid }
                end
                -- Staged ABOVE the deck -> putObject inserts at the TOP.
                table.insert(contained, 1, row)
            end,
        })
    end

    local function install_deck(names)
        shuffles = 0
        world = {}
        card_rows = {}
        deck = physical_deck(names)
        State.players.player1.deck = {}
        for _, n in ipairs(names) do
            table.insert(State.players.player1.deck, n)
        end
        Bridge._resolve_deck = function(pk)
            if pk == "player1" then
                return deck
            end
            return nil
        end
        -- S39: an object exists on the table only if something put it there.
        -- Unknown guids fall through to the mock's default on purpose -- see
        -- the note on `world`.
        _G.getObjectFromGUID = function(g)
            local obj = world[g]
            if obj then
                return obj
            end
            return saved_get_guid(g)
        end
        return deck
    end

    -- =========================================================
    -- 🔴 S41 / CA-47 -- THE COLLAPSE, which `install_deck` cannot model at all.
    --
    -- `install_deck` stubs `_resolve_deck` to answer the same Deck for ever, the
    -- box sits at {0, 2, 0} (21.4 from the real deck home), and it stubs
    -- `getAllObjects` nowhere. So a deck installed there NEVER collapses, no zone
    -- scan can see anything, and every lone-Card path in bridge.lua is
    -- unreachable from it -- the exact shape of vacuity the four honesty tests at
    -- the top of this file exist to prevent, which is why this is a SEPARATE
    -- fixture rather than a flag on that one.
    --
    -- What it models, all live-measured 2026-09-14
    -- (.superpowers/sdd/s41-ca47-ca49/e0-measurements.md):
    --
    --  * the box sits at DECK_HOME_POSITIONS.player1 = (17, 0.98, -13);
    --  * the take that leaves ONE row COLLAPSES the box: a bare `Card` is in
    --    getAllObjects() the moment takeObject returns, at the home, at RESTING
    --    height (0.95), keeping its ContainedObjects ROW GUID;
    --  * for the rest of that frame `Bridge._resolve_deck` still hands back the
    --    DYING wrapper -- type "Deck", getQuantity() 0, ContainedObjects empty
    --    and readable -- and only afterwards nil. `next_frame()` is that
    --    boundary. It is EXPLICIT rather than time- or call-count-based so a
    --    test can stand on either side of it deliberately; `fire_parked_callbacks`
    --    does not cross it, because the measurement says the wrapper is still
    --    there during the callback;
    --  * a card a take has STAGED reports the position the take asked for
    --    (deck_y + 3) until something moves it, so "a card in mid-air over the
    --    deck home" -- which is what makes a chained second take dangerous -- is
    --    a state this fixture can really produce.
    --
    -- `_G.getAllObjects` is stubbed by the installer. It is in `tts_mock`'s
    -- ISOLATED_MOCKS list, so the file-level snapshot/restore puts it back.
    -- =========================================================

    local COLLAPSE_HOME = { x = 17, y = 0.98, z = -13 }
    ---State of the collapsing deck currently installed (nil when none is).
    local collapsing

    ---A card on the table whose position actually FOLLOWS the moves made on it.
    ---`table_card` above reports (0,0,0) for ever, which cannot express "staged
    ---in mid-air" or "moved out of the scan's reach".
    ---
    ---🔴 A SMOOTH MOVE IS NOT A TELEPORT, and modelling it as one is what hid a
    ---LIVE DEFECT (E.4, measured 2026-09-14). `setPositionSmooth` records the
    ---target, leaves the card WHERE IT IS, and answers `isSmoothMoving()` true
    ---until it lands; the card lands, and the flag clears, on `next_frame()`.
    ---Measured: a card is still at the deck home, at resting height, with
    ---`isSmoothMoving()` true, for ~30 frames after a take that flies it to the
    ---hand -- which is exactly long enough for the next take's lone-Card scan to
    ---pick it up as "the deck". A fixture that teleports cannot produce that
    ---state, so every chained-take test here was proving less than it looked.
    ---@param guid string
    ---@param name string
    ---@param pos table {x=,y=,z=} where the card IS when it appears
    ---@param glide_to table|nil a smooth move already under way when it appears
    ---  (TTS's own behaviour for a take with `smooth` left at its default)
    ---@return table
    local function moving_card(guid, name, pos, glide_to)
        local calls = {}
        local at = { x = pos.x, y = pos.y, z = pos.z }
        local smooth_target = nil
        local function move_to(q)
            at = { x = q.x or at.x, y = q.y or at.y, z = q.z or at.z }
        end
        local obj = _tts_mock.make_object({
            guid = guid,
            type = "Card",
            getName = function()
                return name
            end,
            getPosition = function()
                return { x = at.x, y = at.y, z = at.z }
            end,
            isSmoothMoving = function()
                return smooth_target ~= nil
            end,
            setLock = function(v)
                table.insert(calls, { name = "setLock", arg = v })
            end,
            setPosition = function(q)
                -- setPosition IS instant in TTS -- it is the teleport, and the
                -- hand-lift workaround depends on that difference.
                table.insert(calls, { name = "setPosition", arg = q })
                smooth_target = nil
                move_to(q)
            end,
            setPositionSmooth = function(q)
                table.insert(calls, { name = "setPositionSmooth", arg = q })
                smooth_target = { x = q.x or at.x, y = q.y or at.y, z = q.z or at.z }
            end,
            setRotation = function(r)
                table.insert(calls, { name = "setRotation", arg = r })
            end,
        })
        obj._calls = calls
        ---Land whatever smooth move is in flight. Called by `next_frame()`.
        obj._land = function()
            if smooth_target then
                move_to(smooth_target)
                smooth_target = nil
            end
        end
        if glide_to then
            smooth_target = { x = glide_to.x or at.x, y = glide_to.y or at.y, z = glide_to.z or at.z }
        end
        card_rows[guid] = name
        world[guid] = obj
        return obj
    end

    ---@param names string[]
    ---@return table deck, table state
    local function collapsing_deck(names)
        local contained = {}
        for i, n in ipairs(names) do
            table.insert(contained, { Nickname = n, GUID = string.format("cdk%03d", i) })
        end
        local state = { dying = false, dead = false, lone = nil }
        state.dying_deck = _tts_mock.make_object({
            guid = "collapsing_dying",
            type = "Deck",
            _contained_objects = {},
            getQuantity = function()
                return 0
            end,
            getPosition = function()
                return { x = COLLAPSE_HOME.x, y = 1.01, z = COLLAPSE_HOME.z }
            end,
            takeObject = function()
                -- 🔴 IN TTS THIS IS A CLR NullReferenceException that BYPASSES
                -- pcall and silently aborts the rest of the callback -- measured.
                -- A plain Lua error is as close as a spec can get, and it is
                -- deliberately loud: nothing may ever call this.
                error("takeObject on a zero-row dying Deck -- a CLR NRE in TTS")
            end,
        })
        state.deck = _tts_mock.make_object({
            guid = "collapsing_deck",
            type = "Deck",
            _contained_objects = contained,
            getQuantity = function()
                return #contained
            end,
            getPosition = function()
                return { x = COLLAPSE_HOME.x, y = COLLAPSE_HOME.y, z = COLLAPSE_HOME.z }
            end,
            shuffle = function()
                shuffles = shuffles + 1
                local first = table.remove(contained, 1)
                table.insert(contained, first)
            end,
            takeObject = function(params)
                params = params or {}
                local idx
                if params.guid then
                    for i, c in ipairs(contained) do
                        if c.GUID == params.guid then
                            idx = i
                            break
                        end
                    end
                elseif params.top and #contained > 0 then
                    idx = 1
                end
                if not idx then
                    return nil
                end
                local row = table.remove(contained, idx)
                local pos = params.position or { x = COLLAPSE_HOME.x, y = COLLAPSE_HOME.y + 3, z = COLLAPSE_HOME.z }
                -- 🔴 `smooth` DECIDES WHERE THE CARD APPEARS, and the two takers
                -- in the engine pass different things. `_take_deck_card` passes
                -- `smooth = false` and the card really does appear at `position`
                -- (deck_y + 3, staged in the air). `Bridge.draw_card` leaves
                -- `smooth` at its default, and TTS then SPAWNS THE CARD AT THE
                -- DECK -- resting height, distance 0.00 from the home -- and
                -- glides it to `position` over ~30 frames. Live-measured in E.4,
                -- and it is the whole of the defect that session found: for those
                -- frames every drawn card is a lone-Card candidate.
                local card
                if params.smooth == false then
                    card = moving_card(row.GUID, row.Nickname, pos)
                else
                    card =
                        moving_card(row.GUID, row.Nickname, { x = COLLAPSE_HOME.x, y = 0.99, z = COLLAPSE_HOME.z }, pos)
                end
                if #contained == 1 then
                    -- THE COLLAPSE. The last row becomes a bare Card at the home,
                    -- keeping its own row GUID, and the box starts dying.
                    local last = table.remove(contained, 1)
                    state.lone =
                        moving_card(last.GUID, last.Nickname, { x = COLLAPSE_HOME.x, y = 0.95, z = COLLAPSE_HOME.z })
                    state.dying = true
                end
                if deferred_callbacks and params.callback_function then
                    table.insert(parked_callbacks, function()
                        params.callback_function(card)
                    end)
                    return card
                end
                if params.callback_function then
                    params.callback_function(card)
                end
                return card
            end,
        })
        return state.deck, state
    end

    ---Install a deck that really collapses. See the block comment above.
    ---@param names string[]
    ---@return table deck
    local function install_collapsing_deck(names)
        shuffles = 0
        world = {}
        card_rows = {}
        deferred_callbacks = false
        parked_callbacks = {}
        local d, state = collapsing_deck(names)
        deck = d
        collapsing = state
        State.players.player1.deck = {}
        for _, n in ipairs(names) do
            table.insert(State.players.player1.deck, n)
        end
        Bridge._resolve_deck = function(pk)
            if pk ~= "player1" then
                return nil
            end
            if not state.dying then
                return state.deck
            end
            if state.dead then
                return nil
            end
            return state.dying_deck
        end
        _G.getObjectFromGUID = function(g)
            local obj = world[g]
            if obj then
                return obj
            end
            return saved_get_guid(g)
        end
        _G.getAllObjects = function()
            -- ENUMERATED BY GUID, not by `pairs`. The scan is nearest-wins and
            -- two cards at the deck home really do tie at distance 0.00, so a
            -- hash-order walk makes the outcome of a tie depend on the run --
            -- a test that is falsely green some fraction of the time.
            local guids = {}
            for g in pairs(world) do
                table.insert(guids, g)
            end
            table.sort(guids)
            local out = {}
            for _, g in ipairs(guids) do
                table.insert(out, world[g])
            end
            if state.dead then
                return out
            end
            table.insert(out, state.dying and state.dying_deck or state.deck)
            return out
        end
        return deck
    end

    ---Cross the frame boundary: every smooth move in flight lands, the dying
    ---wrapper's GUID goes dead and `Bridge._resolve_deck` answers nil from here
    ---on.
    local function next_frame()
        for _, obj in pairs(world) do
            if obj._land then
                obj._land()
            end
        end
        if collapsing then
            collapsing.dead = true
        end
    end

    ---Every card the collapsing fixture still calls part of the deck: the box's
    ---rows, plus every Card actually LYING at the home that no take is currently
    ---flying away.
    ---
    ---🔴 IT WALKS `world`, and that is not tidiness. It used to look only at the
    ---box's rows plus `collapsing.lone`, so a card a take STAGED at the home and
    ---then never moved was structurally invisible to it -- and this helper is the
    ---only physical evidence the "nothing is left at the deck home" assertions
    ---have. A card still gliding away is NOT counted: it has left the deck, it
    ---just has not arrived yet.
    ---@return string[]
    local function collapsed_deck_names()
        local out = {}
        local counted = {}
        local data = collapsing and collapsing.deck.getData()
        for _, c in ipairs((data and data.ContainedObjects) or {}) do
            table.insert(out, c.Nickname)
            counted[c.GUID] = true
        end
        local guids = {}
        for g in pairs(world) do
            table.insert(guids, g)
        end
        table.sort(guids)
        for _, g in ipairs(guids) do
            local obj = world[g]
            if not counted[g] and obj.type == "Card" then
                local p = obj.getPosition()
                local near = math.abs(p.x - COLLAPSE_HOME.x) < 1.5 and math.abs(p.z - COLLAPSE_HOME.z) < 1.5
                local flying = obj.isSmoothMoving and obj.isSmoothMoving()
                if near and not flying then
                    table.insert(out, obj.getName())
                end
            end
        end
        return out
    end

    ---No physical layer at all -- the headless case every pre-fixture spec runs
    ---in, and a DIFFERENT situation from "the deck exists but refused".
    local function install_no_deck(names)
        shuffles = 0
        world = {}
        card_rows = {}
        deck = nil
        State.players.player1.deck = {}
        for _, n in ipairs(names) do
            table.insert(State.players.player1.deck, n)
        end
        Bridge._resolve_deck = function()
            return nil
        end
    end

    local function physical_names()
        local out = {}
        local data = deck.getData()
        for _, c in ipairs((data and data.ContainedObjects) or {}) do
            table.insert(out, c.Nickname)
        end
        return out
    end

    local function multiset(list)
        local m = {}
        for _, v in ipairs(list) do
            m[v] = (m[v] or 0) + 1
        end
        return m
    end

    ---A snapshot of a list taken BEFORE the call under test. Needed because
    ---`Phases._shuffle_deck` permutes the engine's deck IN PLACE: a reference
    ---held across the call is the same table and compares equal to itself, so
    ---"the deck was left alone" has to be measured against a copy.
    ---@param list string[]
    ---@return string[]
    local function copy_list(list)
        local out = {}
        for _, v in ipairs(list or {}) do
            table.insert(out, v)
        end
        return out
    end

    ---Count every `Phases._shuffle_deck` call for the duration of one test.
    ---
    ---🔴 THE ONLY DETERMINISTIC DETECTOR FOR CA-44's SHAPE, and the S38 tests
    ---lean on it for that reason. A logical Fisher-Yates PERMUTES IN PLACE: it
    ---changes no membership, so every `count_in` / multiset assertion is green
    ---under both the bug and the fix, and an order assertion is falsely green
    ---whenever the shuffle happens to return the identity permutation -- 1 time
    ---in 24 on a 4-card deck, which is exactly how one S38 test went green on 1
    ---of 21 `--shuffle` runs before this was used there. Plain `busted` cannot
    ---show that: a fixed test order fixes the RNG stream. Counting calls has no
    ---such escape.
    ---@return fun(): integer
    local function spy_logical_shuffle()
        local n = 0
        local real = Phases._shuffle_deck
        Phases._shuffle_deck = function(pk)
            n = n + 1
            return real(pk)
        end
        finally(function()
            Phases._shuffle_deck = real
        end)
        return function()
            return n
        end
    end

    ---Capture every printToAll line so a test can assert the engine SAID
    ---something, not merely that state ended up right. _tts_mock's snapshot list
    ---includes printToAll, so after_each puts the real stub back.
    local function capture_prints()
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        return lines
    end

    local function any_line_matches(lines, needle)
        for _, l in ipairs(lines) do
            if string.find(l, needle, 1, true) then
                return true
            end
        end
        return false
    end

    local function count_in(list, name)
        local n = 0
        for _, v in ipairs(list or {}) do
            if v == name then
                n = n + 1
            end
        end
        return n
    end

    before_each(function()
        saved_resolve = Bridge._resolve_deck
        saved_get_guid = _G.getObjectFromGUID
        collapsing = nil
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
    end)

    after_each(function()
        Bridge._resolve_deck = saved_resolve
    end)

    -- =========================================================
    -- The fixture's own honesty checks. They run first on purpose:
    -- if any one of these goes red, every assertion below it is
    -- vacuous rather than wrong, which is the failure mode that
    -- hid CA-44 for the whole of Stage 2.
    -- =========================================================

    describe("the fixture is honest", function()
        it("Bridge.shuffle_deck really resyncs the logical deck from the physical one", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            State.players.player1.deck = { "WRONG" }
            Bridge.shuffle_deck("player1")
            assert.are.equal(3, #State.players.player1.deck, "resync rebuilt the logical deck from the physical one")
            assert.are.same(
                multiset({ "Alpha", "Bravo", "Charlie" }),
                multiset(State.players.player1.deck),
                "and rebuilt it from the fixture's actual contents"
            )
        end)

        it("a card dropped BELOW the deck really merges back at the bottom", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            deck.takeObject({ top = true, position = { x = 0, y = deck_y - 1.5, z = 0 }, smooth = false })
            assert.are.same(
                { "Bravo", "Charlie", "Alpha" },
                physical_names(),
                "without this the whole move_deck_top_to_bottom mechanism is untested"
            )
        end)

        it("putObject really inserts a card staged above the deck at the TOP", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            local card = deck.takeObject({ guid = "dkc002", position = { x = 0, y = deck_y + 3, z = 0 } })
            assert.are.same({ "Alpha", "Charlie" }, physical_names(), "the take really removed row 2")
            deck.putObject(card)
            assert.are.same({ "Bravo", "Alpha", "Charlie" }, physical_names(), "and putObject really put it on top")
        end)

        it("shuffle() really reorders the physical deck", function()
            -- The FIFTH mechanism, and it was the one without an honesty test.
            -- The fixture's own comment says "a no-op shuffle would let an
            -- order-agreement assertion pass by accident" -- and one live
            -- assertion depends on exactly that: Call to Arms' no-item branch
            -- asserts the two decks agree IN ORDER, "not merely the same
            -- multiset", which is trivially true if the shuffle moves nothing.
            install_deck({ "Alpha", "Bravo", "Charlie" })

            deck.shuffle()

            assert.are_not.same(
                { "Alpha", "Bravo", "Charlie" },
                physical_names(),
                "an inert shuffle makes every order-agreement assertion in this file vacuous"
            )
            assert.are.same(
                multiset({ "Alpha", "Bravo", "Charlie" }),
                multiset(physical_names()),
                "and it must reorder, not lose or invent cards"
            )
        end)

        it("a LOCKED deck really refuses the merge silently", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            deck.setLock(true)
            deck.takeObject({ top = true, position = { x = 0, y = deck_y - 1.5, z = 0 }, smooth = false })
            assert.are.same(
                { "Bravo", "Charlie" },
                physical_names(),
                "the card left and did NOT come back -- exactly the live-observed silent failure the "
                    .. "lock guards exist to prevent. A lock-guard test that passes without this is vacuous."
            )
        end)

        it("a card taken AWAY from the deck does not merge back", function()
            -- THE EIGHTH MECHANISM (S39), and it is the other half of the merge
            -- above rather than a new one: the drop-below merge is positional
            -- in x and z as well as y. Without this the deck->DOCK take bounces
            -- straight back into the deck box -- silently, while the engine
            -- believes the card left -- and every CA-41 assertion below it
            -- measures a card that never moved.
            install_deck({ "Alpha", "Bravo", "Charlie" })

            deck.takeObject({ guid = "dkc002", position = { x = 0, y = deck_y - 1.05, z = -2.5 } })

            assert.are.same({ "Alpha", "Charlie" }, physical_names(), "the card is on the table, not in the box")
        end)

        it("putObject really accepts a card the deck never handed out", function()
            -- THE SIXTH MECHANISM (S39). A docked attachment coming home is a
            -- card this deck did not take out, and the old fixture returned
            -- early for exactly those -- so every dock->deck assertion below
            -- would have measured a no-op while reading green.
            install_deck({ "Alpha", "Bravo" })
            local foreign = table_card("dockedcard", "Charlie")

            deck.putObject(foreign)

            assert.are.same({ "Charlie", "Alpha", "Bravo" }, physical_names(), "and it lands on TOP, like any merge")
        end)

        it("getObjectFromGUID really resolves table cards, and still falls through for the rest", function()
            -- THE SEVENTH (S39), and it is a guard as much as a mechanism:
            -- tts_mock's default answers EVERY guid with a fresh object, so a
            -- test could 'resolve' a docked card that was never created.
            install_deck({ "Alpha" })
            local card = table_card("dockedcard", "Charlie")

            assert.are.equal(card, getObjectFromGUID("dockedcard"), "a registered card resolves to ITSELF")
            assert.is_not_nil(
                getObjectFromGUID("some_hand_zone"),
                "and an unregistered guid still falls through to the mock's default -- the hand-zone "
                    .. "lookups the Call to Arms and Echo tests depend on go through it"
            )
        end)

        -- S41: four more, one per mechanism `install_collapsing_deck` adds.
        -- Every claim about a collapsed deck below rests on these.

        it("the collapsing deck really collapses, into a Card at the deck home", function()
            install_collapsing_deck({ "Alpha", "Bravo" })

            deck.takeObject({ guid = "cdk001", position = { x = 17, y = 0.98 + 3, z = -13 } })

            assert.is_not_nil(collapsing.lone, "the last row became a bare Card")
            assert.are.equal("Bravo", collapsing.lone.getName())
            assert.are.equal("cdk002", collapsing.lone.getGUID(), "keeping its own ContainedObjects row GUID")
            local p = collapsing.lone.getPosition()
            assert.are.equal(17, p.x)
            assert.are.equal(-13, p.z)
            assert.is_true(p.y < 1.0, "at RESTING height, not staged in the air")
        end)

        it("the DYING wrapper really answers for the rest of the frame, then nothing", function()
            install_collapsing_deck({ "Alpha", "Bravo" })
            deck.takeObject({ guid = "cdk001", position = { x = 17, y = 3.98, z = -13 } })

            local dying = Bridge._resolve_deck("player1")
            assert.is_not_nil(dying, "the cached GUID still resolves in the take's own frame")
            assert.are.equal("Deck", dying.type)
            assert.are.equal(0, dying.getQuantity())
            assert.are.same({}, dying.getData().ContainedObjects, "zero rows, readable, no throw")

            next_frame()

            assert.is_nil(Bridge._resolve_deck("player1"), "and one frame later the GUID is dead")
        end)

        it("a takeObject on the dying wrapper really blows up -- nothing may call it", function()
            -- In TTS this is a CLR NRE that bypasses pcall and kills the rest of
            -- the callback silently. If this fixture let it succeed, the whole
            -- "never take from a zero-row Deck" rule would be untestable.
            install_collapsing_deck({ "Alpha", "Bravo" })
            deck.takeObject({ guid = "cdk001", position = { x = 17, y = 3.98, z = -13 } })
            local dying = Bridge._resolve_deck("player1")

            assert.has.errors(function()
                dying.takeObject({ top = true })
            end)
        end)

        it("a STAGED card really reports the position the take asked for", function()
            -- Without this the y-band (LONE_CARD_MAX_Y) cannot be exercised here
            -- at all: every card would read (0,0,0) and look like it was resting.
            install_collapsing_deck({ "Alpha", "Bravo", "Charlie" })

            deck.takeObject({ guid = "cdk001", position = { x = 17, y = 0.98 + 3, z = -13 }, smooth = false })
            local staged = getObjectFromGUID("cdk001")

            assert.are.equal(3.98, staged.getPosition().y, "in mid-air over the deck home")
            assert.is_false(staged.isSmoothMoving(), "a smooth = false take is not a flight")
            staged.setPosition({ x = 0, y = 5, z = -28 })
            assert.are.equal(-28, staged.getPosition().z, "and it FOLLOWS a setPosition, which is instant in TTS")
        end)

        it("a SMOOTH move really leaves the card where it is until the next frame", function()
            -- 🔴 THE MECHANISM THAT HID A LIVE DEFECT. This fixture used to
            -- teleport on `setPositionSmooth`, so a just-dealt card was never at
            -- the deck home when the next take's lone-Card scan ran -- which made
            -- every chained-take test here incapable of reproducing E.4, the
            -- defect the session owner then found in the game. In TTS the card
            -- stays put, reports `isSmoothMoving()` true, and arrives ~30 frames
            -- later.
            install_collapsing_deck({ "Alpha", "Bravo", "Charlie" })
            deck.takeObject({ guid = "cdk001", position = { x = 17, y = 3.98, z = -13 }, smooth = false })
            local staged = getObjectFromGUID("cdk001")

            staged.setPositionSmooth({ x = 0, y = 5, z = -28 })

            assert.are.equal(17, staged.getPosition().x, "still over the deck home")
            assert.are.equal(-13, staged.getPosition().z)
            assert.is_true(staged.isSmoothMoving(), "and TTS says so")

            next_frame()

            assert.are.equal(-28, staged.getPosition().z, "it lands a frame later")
            assert.is_false(staged.isSmoothMoving(), "and stops reporting itself in flight")
        end)

        it("a take with SMOOTH left at its default spawns the card AT THE DECK and flies it", function()
            -- The E.4 shape, and the difference between the engine's two takers:
            -- `_take_deck_card` passes `smooth = false` (the card appears where
            -- it asked, in the air); `Bridge.draw_card` does not, and TTS then
            -- spawns the card at the deck at RESTING height and glides it to the
            -- hand -- inside the lone-card y-band, at distance 0.00, for the
            -- whole flight.
            install_collapsing_deck({ "Alpha", "Bravo", "Charlie" })

            deck.takeObject({ guid = "cdk001", position = { x = 0, y = 5, z = -28 } })
            local drawn = getObjectFromGUID("cdk001")

            local p = drawn.getPosition()
            assert.are.equal(17, p.x, "spawned at the deck, not at the destination")
            assert.are.equal(-13, p.z)
            assert.is_true(p.y <= 2.0, "at resting height -- inside LONE_CARD_MAX_Y")
            assert.is_true(drawn.isSmoothMoving(), "and already in flight")
        end)

        it("getAllObjects really reports the collapsing world", function()
            install_collapsing_deck({ "Alpha", "Bravo" })

            local before = getAllObjects()
            assert.are.equal(1, #before, "just the box to begin with")

            deck.takeObject({ guid = "cdk001", position = { x = 17, y = 3.98, z = -13 } })

            assert.are.equal(3, #getAllObjects(), "the dying box, the staged card and the lone card")
            next_frame()
            assert.are.equal(2, #getAllObjects(), "and the box is gone a frame later")
        end)
    end)

    -- =========================================================
    -- Bridge.swap_deck_top_two
    -- =========================================================

    describe("Bridge.swap_deck_top_two", function()
        it("swaps the top two physical cards and leaves the rest alone", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })

            local performed, reason = Bridge.swap_deck_top_two("player1")

            assert.is_true(performed, "reported performed; reason: " .. tostring(reason))
            assert.are.same({ "Bravo", "Alpha", "Charlie", "Delta" }, physical_names())
        end)

        it("works at exactly 3 cards -- the boundary the guard admits", function()
            -- The floor is `< 3`, so 3 must actually succeed. Taking row 2 out
            -- of a 3-card deck leaves 2, which TTS still keeps as a Deck (the
            -- collapse to a bare Card happens at 1), so the reinsert has a real
            -- deck to putObject into.
            install_deck({ "Alpha", "Bravo", "Charlie" })

            local performed, reason = Bridge.swap_deck_top_two("player1")

            assert.is_true(performed, "reason: " .. tostring(reason))
            assert.are.same({ "Bravo", "Alpha", "Charlie" }, physical_names())
        end)

        it("refuses a deck of exactly 2 cards rather than risk the collapse-to-Card rename", function()
            install_deck({ "Alpha", "Bravo" })

            local performed, reason = Bridge.swap_deck_top_two("player1")

            assert.is_false(performed)
            assert.is_string(reason)
            assert.are.same({ "Alpha", "Bravo" }, physical_names(), "and nothing physically moved")
        end)

        it("refuses a LOCKED deck before anything leaves it", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            deck.setLock(true)

            local performed, reason = Bridge.swap_deck_top_two("player1")

            assert.is_false(performed)
            assert.are.equal("deck is locked", reason)
            assert.are.same(
                { "Alpha", "Bravo", "Charlie" },
                physical_names(),
                "nothing may leave a locked deck -- the fixture would strand it, as TTS does"
            )
        end)

        it("refuses when there is no deck object at all", function()
            install_no_deck({ "Alpha", "Bravo", "Charlie" })

            local performed, reason = Bridge.swap_deck_top_two("player1")

            assert.is_false(performed)
            assert.are.equal("deck not found", reason)
        end)

        it("reports FAILURE when takeObject declines by returning nil", function()
            -- 🔴 `pcall` only reports a THROW. TTS's takeObject returns nil when
            -- it declines -- a GUID that is no longer in the container, a deck
            -- mutated between the getData() snapshot and the call -- and the GUID
            -- form is exactly the form that can miss, because these primitives
            -- read the GUID out of a snapshot. A primitive that reports
            -- `performed` on a silent no-op makes the caller commit the logical
            -- half against a deck that never moved: the permanent order desync
            -- this whole change exists to close, arriving through its own gate.
            -- bridge.lua's other takeObject callers all check the return.
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })
            deck.takeObject = function()
                return nil
            end

            local performed, reason = Bridge.swap_deck_top_two("player1")

            assert.is_false(performed)
            assert.is_string(reason)
        end)

        it("does not corrupt the engine's deck when ANOTHER card is in flight", function()
            -- 🔴 FOUND LIVE, NOT IN THE MOCK, AND ONLY BECAUSE OF IT. The first
            -- version of the reinsert check compared a card count captured at
            -- CALL time against one read inside takeObject's callback -- which
            -- TTS fires on a LATER FRAME. Anything else that took a card out
            -- meanwhile (the very next arm of the same batch will do) makes the
            -- counts differ for reasons that have nothing to do with this
            -- operation, so the check fired falsely and its remedy resynced the
            -- engine's list from a deck with cards still mid-flight -- deleting
            -- them. Measured on a real 30-card deck: logical 30 -> 28 while the
            -- physical deck was intact at 30.
            --
            -- The check must therefore be frame-stable: ask whether THIS card is
            -- back, by GUID, not whether a total matches.
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta", "Echo" })
            deferred_merges = true
            deferred_callbacks = true

            Bridge.swap_deck_top_two("player1")
            -- Something else lifts a card while the swap's callback is parked.
            Bridge.move_deck_top_to_bottom("player1")
            fire_parked_callbacks()

            assert.are.equal(
                5,
                #State.players.player1.deck,
                "the engine's list must be untouched -- no card left the deck permanently"
            )
        end)

        it("does not lose a card SILENTLY when the reinsert fails", function()
            -- 🔴 This primitive is the only one of the three that depends on a
            -- second SCRIPTED step (putObject via
            -- Bridge._reinsert_taken_card_into_deck), and every one of that
            -- step's failure modes is silent. Without a check here the deck
            -- quietly loses a card while the caller is told the swap worked --
            -- a COUNT desync, which is worse than an order one.
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })
            deck.putObject = function() end -- TTS refusing, exactly as it does
            local lines = capture_prints()

            Bridge.swap_deck_top_two("player1")

            -- Asserts the beacon text that is actually emitted. An earlier
            -- version also allowed a match on the card name, which
            -- _swap_lost_card never prints -- a dead disjunct that made the
            -- assertion look broader than it was.
            assert.is_true(
                any_line_matches(lines, "could not return a card"),
                "a lost card must be reported, not swallowed"
            )
            -- ⚠️ REPORTED, AND DELIBERATELY NOT REPAIRED HERE. The first version
            -- resynced the engine's list from the deck at this moment, which
            -- reads correct and is destructive: on a later frame other cards may
            -- legitimately be mid-flight, and resyncing then deletes them from
            -- the engine's list outright (measured live: 30 -> 28 against an
            -- intact 30-card deck). A rare TTS refusal is worth a beacon; it is
            -- not worth a repair that fires wrongly in the common case. The next
            -- Bridge.shuffle_deck reconciles safely, once nothing is in flight.
            assert.are.equal(
                4,
                #State.players.player1.deck,
                "the engine's list is left intact for the next shuffle to reconcile"
            )
        end)

        it("refuses a deck that has collapsed to a single Card", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            deck.type = "Card"

            local performed, reason = Bridge.swap_deck_top_two("player1")

            assert.is_false(performed)
            assert.is_string(reason)
        end)
    end)

    -- =========================================================
    -- Bridge.move_deck_second_to_bottom
    -- =========================================================

    describe("Bridge.move_deck_second_to_bottom", function()
        it("moves the SECOND card to the bottom and leaves the top card on top", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })

            local performed, reason = Bridge.move_deck_second_to_bottom("player1")

            assert.is_true(performed, "reported performed; reason: " .. tostring(reason))
            assert.are.same({ "Alpha", "Charlie", "Delta", "Bravo" }, physical_names())
        end)

        it("reports FAILURE when takeObject declines by returning nil", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })
            deck.takeObject = function()
                return nil
            end

            local performed, reason = Bridge.move_deck_second_to_bottom("player1")

            assert.is_false(performed)
            assert.is_string(reason)
        end)

        it("refuses a deck of fewer than 3 cards", function()
            install_deck({ "Alpha", "Bravo" })

            local performed, reason = Bridge.move_deck_second_to_bottom("player1")

            assert.is_false(performed)
            assert.is_string(reason)
            assert.are.same({ "Alpha", "Bravo" }, physical_names())
        end)

        it("refuses a LOCKED deck before anything leaves it", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            deck.setLock(true)

            local performed, reason = Bridge.move_deck_second_to_bottom("player1")

            assert.is_false(performed)
            assert.are.equal("deck is locked", reason)
            assert.are.same({ "Alpha", "Bravo", "Charlie" }, physical_names())
        end)

        it("refuses when there is no deck object at all", function()
            install_no_deck({ "Alpha", "Bravo", "Charlie" })

            local performed, reason = Bridge.move_deck_second_to_bottom("player1")

            assert.is_false(performed)
            assert.are.equal("deck not found", reason)
        end)
    end)

    -- =========================================================
    -- Phases.mirror_deck_top_reorder — the composer.
    --
    -- Three outcomes, not two (the Bridge.shuffle_deck precedent,
    -- bridge.lua:2158-2172): no deck object at all is the HEADLESS
    -- case and must not be treated as a refusal, or every top-of-
    -- deck reorder becomes a no-op that still charges echo.
    -- =========================================================

    describe("Phases.mirror_deck_top_reorder", function()
        it("reports apply-the-logical-half when there is no physical deck at all", function()
            install_no_deck({ "Alpha", "Bravo", "Charlie" })

            assert.is_true(Phases.mirror_deck_top_reorder("player1", "both_top_swap"))
        end)

        it("both_top touches nothing physically and still reports apply", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })

            assert.is_true(Phases.mirror_deck_top_reorder("player1", "both_top"))
            assert.are.same({ "Alpha", "Bravo", "Charlie" }, physical_names())
        end)

        it("both_top_swap swaps the physical top two", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })

            assert.is_true(Phases.mirror_deck_top_reorder("player1", "both_top_swap"))
            assert.are.same({ "Bravo", "Alpha", "Charlie", "Delta" }, physical_names())
        end)

        it("bottom_first sends the physical top card to the bottom", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })

            assert.is_true(Phases.mirror_deck_top_reorder("player1", "bottom_first"))
            assert.are.same({ "Bravo", "Charlie", "Delta", "Alpha" }, physical_names())
        end)

        it("bottom_second sends the physical second card to the bottom", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })

            assert.is_true(Phases.mirror_deck_top_reorder("player1", "bottom_second"))
            assert.are.same({ "Alpha", "Charlie", "Delta", "Bravo" }, physical_names())
        end)

        it("both_bottom sends both peeked cards to the bottom and leaves the rest on top", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })

            assert.is_true(Phases.mirror_deck_top_reorder("player1", "both_bottom"))

            local phys = physical_names()
            assert.are.same({ "Charlie", "Delta" }, { phys[1], phys[2] }, "the remainder keeps its order on top")
            assert.are.same(
                multiset({ "Alpha", "Bravo" }),
                multiset({ phys[3], phys[4] }),
                "and both peeked cards are at the bottom. Their order between themselves is "
                    .. "DELIBERATELY unasserted: the card says 'place any number of them on the bottom "
                    .. "of your deck' and fixes no order, so physics may land them either way round."
            )
        end)

        -- =====================================================
        -- both_bottom under a REAL (asynchronous) physics merge.
        --
        -- 🔴 THESE ARE THE TESTS THE FIRST DESIGN COULD NOT HAVE
        -- PASSED. It chained two `top = true` drops, the second
        -- waiting 60 frames on the first, and two independent
        -- reviewers reproduced a PERMANENT desync from it: the
        -- second drop saw a deck one card short (its own <3 floor
        -- refused it), or the merges raced, or anything touching
        -- the deck inside the window made the divergence stick.
        -- `spec/tts_mock.lua`'s Wait.frames runs inline, so none
        -- of that was visible to busted.
        -- =====================================================

        describe("both_bottom with a deferred (real) physics merge", function()
            before_each(function()
                install_deck({ "Alpha", "Bravo", "Charlie", "Delta", "Echo" })
                deferred_merges = true
            end)

            it("does not need the first merge to have landed before issuing the second", function()
                assert.is_true(Phases.mirror_deck_top_reorder("player1", "both_bottom"))
                settle_merges(false)

                assert.are.same(
                    multiset({ "Alpha", "Bravo", "Charlie", "Delta", "Echo" }),
                    multiset(physical_names()),
                    "both cards must reach the bottom -- no card may be left behind or lost"
                )
                assert.are.same({ "Charlie", "Delta", "Echo" }, {
                    physical_names()[1],
                    physical_names()[2],
                    physical_names()[3],
                }, "and the untouched remainder keeps its order on top")
            end)

            ---Drive Rewrite Destiny's `both_bottom` the way TTS actually runs it:
            ---the resolver's scheduled reconcile is PARKED (as Wait.frames really
            ---parks it) while the two cards are still in flight, the merges then
            ---land in `order`, and only then does the parked callback fire.
            ---
            ---Driving the real scheduled path matters: calling
            ---Phases.settle_deck_reorder by hand would skip
            ---schedule_deck_reorder_settle entirely, including the count guard
            ---that stops a mid-flight resync from deleting the two cards.
            local function cast_both_bottom_and_settle(order)
                local parked = {}
                local real_wait = _G.Wait
                finally(function()
                    _G.Wait = real_wait
                end)
                _G.Wait = {
                    frames = function(fn)
                        table.insert(parked, fn)
                    end,
                    time = real_wait and real_wait.time,
                    condition = real_wait and real_wait.condition,
                    stop = real_wait and real_wait.stop,
                }

                Spells._resolvers["rewrite_destiny"](nil, { "both_bottom" }, "player1")
                assert.are.equal(1, #parked, "the resolver must have scheduled exactly one reconcile")

                settle_merges(order)
                for _, fn in ipairs(parked) do
                    fn()
                end
            end

            it("leaves the two decks in AGREEMENT when the merges land in the other order", function()
                cast_both_bottom_and_settle(true)

                assert.are.same(
                    State.players.player1.deck,
                    physical_names(),
                    "the card fixes no order between the two bottomed cards, so either race outcome "
                        .. "is legal -- but the engine's list must match whichever one happened"
                )
            end)

            it("leaves the two decks in AGREEMENT when the merges land in issue order", function()
                cast_both_bottom_and_settle(false)

                assert.are.same(State.players.player1.deck, physical_names())
            end)

            it("does not resync while the two cards are still in flight", function()
                -- The count guard is what stops the reconcile from deleting the
                -- two in-flight cards out of the engine's list outright.
                Spells._resolvers["rewrite_destiny"](nil, { "both_bottom" }, "player1")

                assert.are.equal(
                    5,
                    #State.players.player1.deck,
                    "the engine's list must still hold all five cards while two are mid-merge"
                )
                assert.are.equal(3, #physical_names(), "and the physical deck is genuinely two short right now")
            end)

            it("reports FAILURE when takeObject declines by returning nil", function()
                deck.takeObject = function()
                    return nil
                end

                local performed, reason = Bridge.move_deck_top_two_to_bottom("player1")

                assert.is_false(performed)
                assert.is_string(reason)
            end)

            it("refuses outright on a deck too small to move both cards, moving neither", function()
                -- The second drop runs while the first card is still out, so a
                -- 3-card deck presents it with 2 -- under the collapse floor.
                -- Refusing up front is what stops a half-applied reorder.
                install_deck({ "Alpha", "Bravo", "Charlie" })
                deferred_merges = true

                local apply, reason = Phases.mirror_deck_top_reorder("player1", "both_bottom")
                settle_merges(false)

                assert.is_false(apply)
                assert.is_string(reason)
                assert.are.same({ "Alpha", "Bravo", "Charlie" }, physical_names(), "neither card moved")
            end)
        end)

        it("the 1-card `bottom` arm sends the only peeked card to the bottom", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })

            assert.is_true(Phases.mirror_deck_top_reorder("player1", "bottom"))
            assert.are.same({ "Bravo", "Charlie", "Delta", "Alpha" }, physical_names())
        end)

        it("reports DO NOT apply, with a reason, when the physical half refuses", function()
            install_deck({ "Alpha", "Bravo" })

            local apply, reason = Phases.mirror_deck_top_reorder("player1", "both_top_swap")

            assert.is_false(apply, "a refused physical half must not be paired with a logical reorder")
            assert.is_string(reason)
            assert.are.same({ "Alpha", "Bravo" }, physical_names())
        end)

        -- =====================================================
        -- Arrangements that are IDENTITY operations at this deck
        -- size. They fall inside the primitives' small-deck floor,
        -- but there is nothing for the physical layer to do, so
        -- refusing them charges the seat 2 echo for a scary
        -- "could not be rearranged" line describing an operation
        -- that would have changed nothing anyway.
        -- =====================================================

        it("accepts `bottom` on a 1-card deck -- top and bottom are the same card", function()
            install_deck({ "Alpha" })

            local apply, reason = Phases.mirror_deck_top_reorder("player1", "bottom")

            assert.is_true(apply, "reason: " .. tostring(reason))
            assert.are.same({ "Alpha" }, physical_names())
        end)

        it("accepts `bottom_second` on a 2-card deck -- the result is the same deck", function()
            install_deck({ "Alpha", "Bravo" })

            local apply, reason = Phases.mirror_deck_top_reorder("player1", "bottom_second")

            assert.is_true(apply, "reason: " .. tostring(reason))
            assert.are.same({ "Alpha", "Bravo" }, physical_names())
        end)

        it("accepts `both_bottom` on a 2-card deck -- the result is the same deck", function()
            install_deck({ "Alpha", "Bravo" })

            local apply, reason = Phases.mirror_deck_top_reorder("player1", "both_bottom")

            assert.is_true(apply, "reason: " .. tostring(reason))
            assert.are.same({ "Alpha", "Bravo" }, physical_names())
        end)

        it("still refuses `bottom_first` on a 2-card deck -- that one is a real swap", function()
            install_deck({ "Alpha", "Bravo" })

            local apply = Phases.mirror_deck_top_reorder("player1", "bottom_first")

            assert.is_false(apply, "bottom_first on two cards means [Bravo, Alpha] -- a genuine reorder")
        end)

        it("refuses an arrangement it does not know rather than silently doing nothing", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })

            local apply, reason = Phases.mirror_deck_top_reorder("player1", "sideways")

            assert.is_false(apply)
            assert.is_string(reason)
        end)
    end)

    -- =========================================================
    -- Phases.mirror_deck_takes_to_hand gains on_done(success).
    --
    -- Echo of Sarstan CASTS the tutored card on the next line, so
    -- it needs to know the take actually landed: on a failure the
    -- mirror's own repair() has already put the card back and
    -- pulled it out of hand, and casting it then would play a
    -- card the player does not hold.
    -- =========================================================

    describe("Phases.mirror_deck_takes_to_hand on_done", function()
        it("reports success once the take and the shuffle have both landed", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            table.insert(State.players.player1.hand, "Bravo")
            Phases._remove_from_deck("player1", "Bravo")

            local calls = {}
            Phases.mirror_deck_takes_to_hand("player1", { "Bravo" }, function(success)
                table.insert(calls, success)
            end)

            assert.are.same({ true }, calls)
            assert.are.equal(0, count_in(physical_names(), "Bravo"), "and the card really left the deck box")
        end)

        it("reports success when there is no physical deck at all -- the headless case", function()
            install_no_deck({ "Alpha", "Bravo", "Charlie" })
            table.insert(State.players.player1.hand, "Bravo")
            Phases._remove_from_deck("player1", "Bravo")

            local calls = {}
            Phases.mirror_deck_takes_to_hand("player1", { "Bravo" }, function(success)
                table.insert(calls, success)
            end)

            assert.are.same(
                { true },
                calls,
                "no physical layer means nothing to diverge from; reporting false here would turn "
                    .. "every tutor into a no-op that still charges echo"
            )
        end)

        it("reports FAILURE when the deck exists but cannot yield the card", function()
            install_deck({ "Alpha", "Charlie", "Delta" })
            table.insert(State.players.player1.hand, "Bravo")

            local calls = {}
            Phases.mirror_deck_takes_to_hand("player1", { "Bravo" }, function(success)
                table.insert(calls, success)
            end)

            assert.are.same({ false }, calls)
            assert.are.equal(
                0,
                count_in(State.players.player1.hand, "Bravo"),
                "repair() pulled it back out of hand, so the caller must not go on to play it"
            )
        end)

        it("fires exactly once across a multi-card tutor", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })
            table.insert(State.players.player1.hand, "Bravo")
            table.insert(State.players.player1.hand, "Delta")
            Phases._remove_from_deck("player1", "Bravo")
            Phases._remove_from_deck("player1", "Delta")

            local calls = {}
            Phases.mirror_deck_takes_to_hand("player1", { "Bravo", "Delta" }, function(success)
                table.insert(calls, success)
            end)

            assert.are.same({ true }, calls)
        end)

        it("reports failure if ANY card of a multi-card tutor could not be taken", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            table.insert(State.players.player1.hand, "Bravo")
            table.insert(State.players.player1.hand, "Delta")
            Phases._remove_from_deck("player1", "Bravo")

            local calls = {}
            Phases.mirror_deck_takes_to_hand("player1", { "Bravo", "Delta" }, function(success)
                table.insert(calls, success)
            end)

            assert.are.same({ false }, calls)
        end)

        it("still works for the existing two-argument callers", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            table.insert(State.players.player1.hand, "Bravo")
            Phases._remove_from_deck("player1", "Bravo")

            assert.has_no.errors(function()
                Phases.mirror_deck_takes_to_hand("player1", { "Bravo" })
            end)
            assert.are.equal(0, count_in(physical_names(), "Bravo"))
        end)

        it("reports FAILURE when the take itself throws", function()
            -- The sibling of the callback's `all_taken = false`, and the one
            -- nothing exercised: `step` wraps the take in its own pcall, and a
            -- THROW out of Bridge.take_deck_card_to_hand means the card's fate is
            -- unknown -- which, for a caller about to PLAY it, is the same answer
            -- as a refusal.
            install_deck({ "Alpha", "Bravo", "Charlie" })
            table.insert(State.players.player1.hand, "Bravo")
            Phases._remove_from_deck("player1", "Bravo")
            local real_take = Bridge.take_deck_card_to_hand
            finally(function()
                Bridge.take_deck_card_to_hand = real_take
            end)
            Bridge.take_deck_card_to_hand = function()
                error("S37: the take blew up")
            end

            local calls = {}
            Phases.mirror_deck_takes_to_hand("player1", { "Bravo" }, function(success)
                table.insert(calls, success)
            end)

            assert.are.same({ false }, calls, "an unknown fate must not read as success")
        end)

        it("still reports when the final shuffle itself throws", function()
            -- 🔴 `report` sits DOWNSTREAM of final_shuffle inside `step`'s
            -- terminal, and that whole terminal runs inside step's own pcall. An
            -- unguarded throw there is swallowed with `advance` already latched,
            -- so on_done fires ZERO times -- and Echo's swift then never
            -- completes, with nothing printed. G2: pcall catches throws, not
            -- silence.
            install_deck({ "Alpha", "Bravo", "Charlie" })
            table.insert(State.players.player1.hand, "Bravo")
            Phases._remove_from_deck("player1", "Bravo")
            local real_shuffle = Bridge.shuffle_deck
            finally(function()
                Bridge.shuffle_deck = real_shuffle
            end)
            Bridge.shuffle_deck = function()
                error("S37: the shuffle blew up")
            end

            local calls = {}
            Phases.mirror_deck_takes_to_hand("player1", { "Bravo" }, function(success)
                table.insert(calls, success)
            end)

            assert.are.equal(
                1,
                #calls,
                "on_done must still fire -- a caller owning a completion contract " .. "freezes the game otherwise"
            )
        end)

        it("reports FAILURE rather than hanging when the take callback never fires", function()
            -- 🔴 THE OTHER WAY TO REACH ZERO REPORTS, and it needs no throw at
            -- all. Bridge.take_deck_card_to_hand has no timeout: if TTS returns a
            -- non-nil object from takeObject but never invokes
            -- callback_function -- card destroyed, deck replaced, a reload inside
            -- the window -- then `finish` never runs, `advance` never runs, and
            -- `report` never runs. Before S37 that leaked nothing observable;
            -- now Echo's swift owns the flow continuation, so it freezes the
            -- resolution stack with nothing printed. G2: pcall catches throws,
            -- not silence.
            install_deck({ "Alpha", "Bravo", "Charlie" })
            table.insert(State.players.player1.hand, "Bravo")
            Phases._remove_from_deck("player1", "Bravo")
            deck.takeObject = function()
                -- A real object handed back, and no callback. Ever.
                return _tts_mock.make_object({ guid = "dkc002" })
            end
            _tts_mock.wait_time_defer(true)

            local calls = {}
            Phases.mirror_deck_takes_to_hand("player1", { "Bravo" }, function(success)
                table.insert(calls, success)
            end)

            assert.are.same({}, calls, "nothing has reported yet -- the callback genuinely never came")
            assert.is_true(_tts_mock.wait_time_pending() > 0, "so a backstop must have been scheduled")

            _tts_mock.wait_time_step()

            assert.are.same({ false }, calls, "and it must report failure rather than leave the caller hanging")
        end)

        it("reports success -- and does nothing -- when asked to mirror an empty list", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })

            local calls = {}
            Phases.mirror_deck_takes_to_hand("player1", {}, function(success)
                table.insert(calls, success)
            end)

            assert.are.same({ true }, calls, "nobody asked for a take, so nothing failed")
            assert.are.same({ "Alpha", "Bravo", "Charlie" }, physical_names())
        end)

        -- =====================================================
        -- Fix round 1, I-3. THE FIVE EFFECTS THIS STAGE EXISTS FOR REACH THE
        -- LAST CARD THROUGH HERE, NOT THROUGH THE CORE DIRECTLY.
        --
        -- Convoke, Echo of Sarstan, Hunter's Sense and Call to Arms' hand branch
        -- all route through this wrapper (spells.lua ×4, spells_swift.lua ×1).
        -- It used to PRE-CHECK `Bridge._resolve_deck` and, on nil, take the
        -- headless exit without ever calling the taker -- so collapse shape (i),
        -- a deck already down to its last card BEFORE the tutor runs, reported
        -- `success = true` while moving nothing. A 30-card deck played down to
        -- one and then tutored is an ordinary endgame state, and the caller went
        -- on to cast a card the table had not handed over.
        --
        -- Shape (ii) -- two takes inside one chain -- was already fixed by the
        -- core, because the dying wrapper still answers the pre-check.
        -- =====================================================

        it("moves the LAST card of a collapsed deck, instead of reporting a phantom success", function()
            install_collapsing_deck({ "Alpha", "Bravo" })
            -- Play the deck down to its last card, the ordinary way.
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Alpha", dest = "hand" } })
            Phases._remove_from_deck("player1", "Alpha")
            next_frame()
            assert.is_nil(Bridge._resolve_deck("player1"), "precondition: the deck box is gone")
            assert.are.equal("Bravo", collapsed_deck_names()[1], "and Bravo is the lone card at the home")

            -- Now tutor that last card, as Convoke or Echo would.
            Phases._remove_from_deck("player1", "Bravo")
            table.insert(State.players.player1.hand, "Bravo")
            local calls = {}
            Phases.mirror_deck_takes_to_hand("player1", { "Bravo" }, function(success)
                table.insert(calls, success)
            end)

            assert.are.same({ true }, calls)
            assert.are.same(
                {},
                collapsed_deck_names(),
                "and the card REALLY left the deck home -- a `true` that moved nothing is what this fixes"
            )
        end)

        it("still shuffles logically when the deck resolve itself FAULTS", function()
            -- 🔴 A REGRESSION THE I-3 CHANGE COULD HAVE INTRODUCED, caught by
            -- walking the path rather than by a reviewer. The deleted pre-check
            -- pcall'd `_resolve_deck`, so a faulting one fell through to
            -- `fallback_shuffle()` and the deck still got shuffled. Without the
            -- pre-check the same fault reaches the TERMINAL instead, where
            -- `Bridge.shuffle_deck` calls `_resolve_deck` BARE, throws, and is
            -- swallowed by the terminal's own guard -- leaving the tutored deck
            -- unshuffled and the player able to read its order. A tutor that does
            -- not shuffle is a different game.
            install_no_deck({ "Alpha", "Bravo", "Charlie" })
            table.insert(State.players.player1.hand, "Bravo")
            Phases._remove_from_deck("player1", "Bravo")
            Bridge._resolve_deck = function()
                error("stale wrapper")
            end
            local logical_shuffles = spy_logical_shuffle()

            local calls = {}
            Phases.mirror_deck_takes_to_hand("player1", { "Bravo" }, function(success)
                table.insert(calls, success)
            end)

            assert.are.same({ true }, calls)
            assert.are.equal(1, logical_shuffles(), "the deck must still be shuffled")
        end)

        it("still reports ok, with a logical shuffle, when there is no deck AND no lone card", function()
            -- The true headless case must be unchanged: no physical layer means
            -- nothing to diverge from, and reporting false would turn every deck
            -- tutor into a no-op that still charges its echo.
            install_no_deck({ "Alpha", "Bravo", "Charlie" })
            table.insert(State.players.player1.hand, "Bravo")
            Phases._remove_from_deck("player1", "Bravo")
            local logical_shuffles = spy_logical_shuffle()

            local calls = {}
            Phases.mirror_deck_takes_to_hand("player1", { "Bravo" }, function(success)
                table.insert(calls, success)
            end)

            assert.are.same({ true }, calls)
            assert.are.equal(1, logical_shuffles(), "and the logical shuffle still happens")
            assert.are.same({ "Bravo" }, State.players.player1.hand, "with no repair -- the logical move stands")
        end)
    end)

    -- =========================================================
    -- S41 / CA-49: Phases.mirror_deck_takes_no_shuffle -- the ORDERED,
    -- per-take, NO-SHUFFLE sibling.
    --
    -- The wrapper above ends in Bridge.shuffle_deck, and that terminal is not an
    -- optional flourish: its bottom-repair puts a failed card back on the BOTTOM,
    -- which is only harmless because the shuffle resyncs the engine's list from
    -- the box afterwards. Five call sites cannot live with a shuffle at all --
    -- Choice of Brutality has none in its printed text, and four legacy passives
    -- re-read `deck[1]` after their take. So this is a SIBLING, not a
    -- generalisation: ten test files monkey-patch Bridge.take_deck_card_to_hand
    -- after load, and phases.lua's own precedent (the resolve-and-test note) is
    -- to decline that refactor.
    -- =========================================================

    describe("Phases.mirror_deck_takes_no_shuffle (S41 CA-49)", function()
        ---The engine half a caller has already done: move `name` out of the deck
        ---into its destination list, exactly as the real callers do before
        ---asking for the mirror.
        local function logically_move(name, dest)
            Phases._remove_from_deck("player1", name)
            table.insert(State.players.player1[dest], name)
        end

        it("reports every take as OK, and shuffles NOTHING, when there is no physical deck", function()
            install_no_deck({ "Alpha", "Bravo", "Charlie" })
            logically_move("Alpha", "hand")
            logically_move("Bravo", "banish")
            local logical_shuffles = spy_logical_shuffle()

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", {
                { name = "Alpha", dest = "hand" },
                { name = "Bravo", dest = "banish" },
            }, function(results)
                got = results
            end)

            assert.is_table(got)
            assert.are.equal(2, #got)
            assert.is_true(got[1].ok)
            assert.is_true(got[2].ok, "no physical layer means nothing to diverge from")
            assert.is_nil(got[1].guid)
            assert.are.equal(0, logical_shuffles(), "and the logical deck is NOT reshuffled")
            assert.are.same({ "Alpha" }, State.players.player1.hand, "the logical move stands")
            assert.are.same({ "Bravo" }, State.players.player1.banish)
        end)

        it("shuffles NEITHER deck on a successful real take", function()
            -- 🔴 The whole reason this function exists. `spy_logical_shuffle` is
            -- the only deterministic detector for a logical Fisher-Yates (it
            -- permutes in place and changes no membership), and the fixture's own
            -- `shuffles` counter is the physical half.
            install_deck({ "Alpha", "Bravo", "Charlie" })
            logically_move("Bravo", "hand")
            local logical_shuffles = spy_logical_shuffle()

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Bravo", dest = "hand" } }, function(results)
                got = results
            end)

            assert.is_true(got[1].ok)
            assert.are.equal(0, logical_shuffles(), "no Phases._shuffle_deck")
            assert.are.equal(0, shuffles, "and no physical shuffle either")
            assert.are.same({ "Alpha", "Charlie" }, physical_names(), "the card really left the box")
            assert.are.same({ "Alpha", "Charlie" }, State.players.player1.deck, "in the SAME order both sides")
        end)

        it("Phases.mirror_deck_takes_to_hand still shuffles -- the regression pin", function()
            -- The sibling must not have been quietly generalised: Echo of Sarstan
            -- and Call to Arms depend on that terminal shuffle.
            install_deck({ "Alpha", "Bravo", "Charlie" })
            logically_move("Bravo", "hand")

            Phases.mirror_deck_takes_to_hand("player1", { "Bravo" })

            assert.is_true(shuffles > 0, "the shuffling mirror still shuffles")
        end)

        it("issues each take only after the previous one has come back", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            logically_move("Alpha", "hand")
            logically_move("Bravo", "discard")
            deferred_callbacks = true
            -- The per-take backstop must not stand in for the callback here:
            -- tts_mock's Wait.time runs INLINE by default, which would fire the
            -- give-up path in the same breath as the take and make "the second
            -- take waited" indistinguishable from "the first one was abandoned".
            _tts_mock.wait_time_defer(true)
            local issued = 0
            local real_take = deck.takeObject
            deck.takeObject = function(params)
                issued = issued + 1
                return real_take(params)
            end

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", {
                { name = "Alpha", dest = "hand" },
                { name = "Bravo", dest = "discard" },
            }, function(results)
                got = results
            end)

            assert.are.equal(1, issued, "the second take must not be in flight beside the first")
            assert.is_nil(got, "and nothing has reported yet")

            fire_parked_callbacks()
            assert.are.equal(2, issued)
            fire_parked_callbacks()

            assert.is_table(got)
            assert.is_true(got[1].ok)
            assert.is_true(got[2].ok)
        end)

        it("reports the physical GUID of each card it moved", function()
            install_deck({ "Alpha", "Bravo" })
            logically_move("Bravo", "banish")

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Bravo", dest = "banish" } }, function(results)
                got = results
            end)

            assert.are.equal("dkc002", got[1].guid, "the row's own GUID, which a caller can bind or move later")
        end)

        it("puts a failed take back on TOP of the deck and out of its destination list", function()
            -- 🔴 TOP, not bottom. The shuffling sibling repairs to the bottom and
            -- gets away with it because its terminal shuffle resyncs the list
            -- from the box; with no shuffle, the bottom is simply the wrong
            -- place, and every caller of this function re-reads deck[1].
            install_deck({ "Alpha", "Bravo", "Charlie" })
            logically_move("Missing", "hand") -- not in the deck at all
            local lines = capture_prints()

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Missing", dest = "hand" } }, function(results)
                got = results
            end)

            assert.is_false(got[1].ok)
            assert.is_string(got[1].reason)
            assert.are.equal("Missing", State.players.player1.deck[1], "back on TOP")
            assert.are.equal(0, count_in(State.players.player1.hand, "Missing"), "and out of the hand")
            assert.is_true(any_line_matches(lines, "Missing"), "and the engine says which card it could not pull")
        end)

        it("restores two failed takes in their original peek order", function()
            install_deck({ "Alpha" })
            logically_move("Ghost1", "hand")
            logically_move("Ghost2", "banish")

            Phases.mirror_deck_takes_no_shuffle("player1", {
                { name = "Ghost1", dest = "hand" },
                { name = "Ghost2", dest = "banish" },
            })

            assert.are.same(
                { "Ghost1", "Ghost2", "Alpha" },
                State.players.player1.deck,
                "the two cards were peeked in this order and must go back in it"
            )
            assert.are.same({}, State.players.player1.hand)
            assert.are.same({}, State.players.player1.banish)
        end)

        it("refuses a destination it does not know, and touches nothing for it", function()
            install_deck({ "Alpha", "Bravo" })
            logically_move("Bravo", "hand")

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Bravo", dest = "the moon" } }, function(results)
                got = results
            end)

            assert.is_false(got[1].ok)
            assert.are.equal("unknown destination", got[1].reason)
            assert.are.same({ "Alpha", "Bravo" }, physical_names(), "nothing physical moved")
            assert.are.same({ "Bravo" }, State.players.player1.hand, "and no list was guessed at and rewritten")
        end)

        it("gives up on a take whose callback never arrives, and carries on", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            logically_move("Alpha", "hand")
            logically_move("Bravo", "hand")
            deck.takeObject = function()
                -- A real object handed back, and no callback. Ever.
                return _tts_mock.make_object({ guid = "never" })
            end
            _tts_mock.wait_time_defer(true)

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", {
                { name = "Alpha", dest = "hand" },
                { name = "Bravo", dest = "hand" },
            }, function(results)
                got = results
            end)

            assert.is_nil(got, "the first take genuinely never came back")
            assert.is_true(_tts_mock.wait_time_pending() > 0, "so a backstop must be armed for it")

            _tts_mock.wait_time_step() -- the first take's backstop
            _tts_mock.wait_time_step() -- the second's

            assert.is_table(got, "the chain must not be left hanging")
            assert.is_false(got[1].ok)
            assert.is_false(got[2].ok)
            assert.are.same(
                { "Alpha", "Bravo", "Charlie" },
                State.players.player1.deck,
                "both cards repaired to the top in peek order"
            )
        end)

        it("beacons, and mutates nothing, when a take answers AFTER its backstop", function()
            install_deck({ "Alpha", "Bravo" })
            logically_move("Alpha", "hand")
            local late
            deck.takeObject = function(params)
                late = function()
                    if params and params.callback_function then
                        params.callback_function(_tts_mock.make_object({ guid = "latecard" }))
                    end
                end
                return _tts_mock.make_object({ guid = "latecard" })
            end
            _tts_mock.wait_time_defer(true)

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Alpha", dest = "hand" } }, function(results)
                got = results
            end)
            _tts_mock.wait_time_step()

            assert.is_false(got[1].ok)
            local deck_after = copy_list(State.players.player1.deck)
            local lines = capture_prints()

            late()

            assert.are.same(deck_after, State.players.player1.deck, "a late answer must not re-mutate anything")
            assert.is_true(
                any_line_matches(lines, "after the timeout"),
                "but it must SAY the two decks may now disagree"
            )
        end)

        it("never throws when a take throws, and counts it as that take failing", function()
            install_deck({ "Alpha", "Bravo" })
            logically_move("Alpha", "hand")
            local real_take = Bridge.take_deck_card_to_hand
            finally(function()
                Bridge.take_deck_card_to_hand = real_take
            end)
            Bridge.take_deck_card_to_hand = function()
                error("stale wrapper")
            end

            local got
            assert.has_no.errors(function()
                Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Alpha", dest = "hand" } }, function(results)
                    got = results
                end)
            end)

            assert.is_false(got[1].ok)
            assert.are.equal("Alpha", State.players.player1.deck[1], "and the card goes back on top")
        end)

        it("looks the taker up at call time, so a spec's monkey-patch is honoured", function()
            -- Ten test files patch Bridge.take_deck_card_to_hand after load. A
            -- taker captured at definition time would ignore all of them.
            install_deck({ "Alpha" })
            local real_take = Bridge.take_deck_card_to_banish
            finally(function()
                Bridge.take_deck_card_to_banish = real_take
            end)
            local seen
            Bridge.take_deck_card_to_banish = function(_, name, cb)
                seen = name
                cb(true, nil, "patched01")
            end

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Alpha", dest = "banish" } }, function(results)
                got = results
            end)

            assert.are.equal("Alpha", seen)
            assert.are.equal("patched01", got[1].guid)
        end)

        it("still fires on_done exactly once when the callback itself throws", function()
            install_deck({ "Alpha" })
            logically_move("Alpha", "hand")
            local calls = 0

            assert.has_no.errors(function()
                Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Alpha", dest = "hand" } }, function()
                    calls = calls + 1
                    error("the caller's own tail blew up")
                end)
            end)

            assert.are.equal(1, calls)
            assert.are.equal(
                "deck_mirror_on_done",
                State._decision_gave_up,
                "and it is recorded where a bot can read it -- the one counter that sees every "
                    .. "decision callback, since the bot cannot read chat"
            )
        end)

        it("a DRAW still gliding to the hand is not the deck: the take finds the lone card (S41 L6-1)", function()
            -- 🔴 THE LIVE DEFECT, END TO END. E.4, measured in the game on
            -- 2026-09-14: eight `Bridge.draw_card` calls in one exec, then a
            -- legacy's take in the same frame, on a deck at its last cards. The
            -- drawn cards were still sitting AT THE DECK HOME at resting height
            -- -- TTS spawns a default-smooth take at the deck and glides it --
            -- so they were lone-Card candidates tying at distance 0.00, and
            -- `draw_card` writes no in-flight guid. A drawn card won the scan
            -- and the take reported "'Herald of Salvation' not found in deck" on
            -- a deck that was lying right there.
            -- Both cards are at distance 0.00 here, as they are in TTS; the
            -- fixture enumerates by guid, so without the fix the DRAWN one (the
            -- lower guid) wins the tie deterministically.
            install_collapsing_deck({ "Alpha", "Bravo" })
            Bridge._deck_guids.player1 = "collapsing_deck"

            assert.are.equal("Alpha", Bridge.draw_card("player1"))

            local drawn = world["cdk001"]
            assert.is_true(drawn.isSmoothMoving(), "PRECONDITION: the draw is still in flight")
            local p = drawn.getPosition()
            assert.are.equal(17, p.x, "PRECONDITION: and still over the deck home")
            assert.is_true(p.y <= 2.0, "PRECONDITION: at resting height, inside the y-band")

            -- The same frame: an effect that draws and then tutors (Hammerhaft's
            -- Heritage inside Barter, a refresh draw followed by a tutor).
            logically_move("Bravo", "banish")
            local got
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Bravo", dest = "banish" } }, function(results)
                got = results
            end)

            assert.is_true(got[1].ok, "the deck's last card is right there; the take must find it")
            assert.are.equal("cdk002", got[1].guid, "the LONE card, not the one the draw is still delivering")
            assert.are.equal(1, count_in(State.players.player1.banish, "Bravo"))
            local banish_move
            for _, c in ipairs(world["cdk002"]._calls or {}) do
                if c.name == "setPositionSmooth" then
                    banish_move = c.arg
                end
            end
            assert.are.equal(23, banish_move and banish_move.x, "and it went to the banish pile")
        end)

        it("repairs, rather than shrugging, when every card at the home is unusable (S41 L5-4)", function()
            -- The other side of the two-reason split. With BOTH cards still in
            -- flight there is no usable candidate at all -- but there are cards
            -- at the home, so this is a DIVERGENCE, not a headless seat, and the
            -- mirror owes a repair and a beacon rather than a silent `ok`.
            install_collapsing_deck({ "Alpha", "Bravo" })
            Bridge._deck_guids.player1 = "collapsing_deck"
            local lines = capture_prints()
            Bridge.draw_card("player1")
            Bridge.draw_card("player1")
            assert.is_true(world["cdk001"].isSmoothMoving(), "PRECONDITION: both draws are in flight")
            assert.is_true(world["cdk002"].isSmoothMoving())

            -- The engine believes it still holds a card the table cannot give it.
            State.players.player1.deck = { "Ghost" }
            logically_move("Ghost", "hand")
            local got
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Ghost", dest = "hand" } }, function(results)
                got = results
            end)

            assert.is_false(got[1].ok, "cards at the home that cannot be the deck are a divergence")
            assert.are.equal("Ghost", State.players.player1.deck[1], "so the mirror repairs it to the TOP")
            assert.are.equal(0, count_in(State.players.player1.hand, "Ghost"), "and pulls it back out of the hand")
            assert.is_true(any_line_matches(lines, "could not pull"), "and says so")
        end)

        it("surfaces the card OBJECT on each result, not only its guid (S41 L6-2)", function()
            -- A card the take has just spawned is not guaranteed resolvable by
            -- `getObjectFromGUID` in the frame it was taken -- the reason the core
            -- hands `place` the object rather than re-resolving it. A caller that
            -- has to act on that card later (Chaotic Impulse's two put-it-back
            -- exits) needs the same thing, and had only the guid.
            install_deck({ "Alpha", "Bravo" })
            logically_move("Alpha", "hand")

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Alpha", dest = "hand" } }, function(results)
                got = results
            end)

            assert.is_true(got[1].ok)
            assert.are.equal("dkc001", got[1].guid)
            assert.are.equal(world["dkc001"], got[1].obj, "and the object the take was handed, by identity")
        end)

        it("reports an empty take list without touching anything", function()
            install_deck({ "Alpha", "Bravo" })

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", {}, function(results)
                got = results
            end)

            assert.are.same({}, got)
            assert.are.same({ "Alpha", "Bravo" }, physical_names())
        end)

        -- =====================================================
        -- End to end on a deck that really collapses. This is the shape every
        -- caller of this function actually hits: two cards peeked, two cards
        -- taken, and the SECOND take runs against a box that no longer exists.
        -- =====================================================

        it("mirrors both takes of a real 2-card deck, the second through the lone Card", function()
            install_collapsing_deck({ "Alpha", "Bravo" })
            -- M-4: install_collapsing_deck stubs _resolve_deck rather than caching
            -- a guid, so without this the `is_nil` at the end could not go red.
            -- Seeded with the box's real guid, which is what play would leave here.
            Bridge._deck_guids.player1 = "collapsing_deck"
            logically_move("Alpha", "hand")
            logically_move("Bravo", "banish")

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", {
                { name = "Alpha", dest = "hand" },
                { name = "Bravo", dest = "banish" },
            }, function(results)
                got = results
            end)

            assert.is_table(got)
            assert.is_true(got[1].ok, "the first take goes by row, out of a real box")
            assert.is_true(got[2].ok, "and the second finds the bare Card the box collapsed into")
            assert.are.equal("cdk002", got[2].guid, "which keeps its own row GUID")
            assert.are.same({}, collapsed_deck_names(), "nothing is left at the deck home")
            assert.are.same({}, State.players.player1.deck)
            assert.is_nil(Bridge._deck_guids.player1, "and the dead deck is not still cached")
        end)

        it("mirrors the second take a FRAME later too, when the box GUID is already dead", function()
            install_collapsing_deck({ "Alpha", "Bravo" })
            logically_move("Alpha", "hand")
            logically_move("Bravo", "discard")

            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Alpha", dest = "hand" } })
            next_frame()

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Bravo", dest = "discard" } }, function(results)
                got = results
            end)

            assert.is_true(got[1].ok, "a dead deck GUID is the collapse, not a headless table")
            assert.are.same({}, collapsed_deck_names())
        end)

        it("tells a COLLAPSED deck apart from a HEADLESS one: a wrong lone card is a failure", function()
            -- 🔴 THE DISTINCTION THE WHOLE HEADLESS RULE TURNS ON. Both cases
            -- reach the taker with `_resolve_deck` answering nil. Headless (no
            -- table at all) must report ok and leave the logical move standing;
            -- a collapsed deck whose last card is NOT the one asked for is a real
            -- divergence and must be repaired.
            install_collapsing_deck({ "Alpha", "Bravo" })
            logically_move("Alpha", "hand")
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Alpha", dest = "hand" } })
            next_frame()
            logically_move("Bravo", "banish")

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Charlie", dest = "banish" } }, function(results)
                got = results
            end)

            assert.is_false(got[1].ok, "the deck exists -- as one loose card -- and it is not Charlie")
            assert.are.equal("Bravo", collapsed_deck_names()[1], "and Bravo is still sitting at the home")
        end)

        -- =====================================================
        -- Fix round 1. Each of these went RED on the code as first written.
        -- =====================================================

        it("does NOT restore a card the destination list no longer holds (I-1)", function()
            -- 🔴 THE REPAIR CAN FABRICATE A CARD. The sibling wrapper guards this
            -- (`if removed_from_hand then`) and this one dropped the condition.
            -- Five seconds is a long time: the take is issued, TTS never answers,
            -- and the player plays or discards the card out of hand meanwhile --
            -- perfectly legal, they are physically holding it. The backstop then
            -- removes nothing and STILL puts the name on top of the deck, so the
            -- engine holds two copies where the table has one.
            install_deck({ "Alpha", "Bravo" })
            logically_move("Alpha", "hand")
            deck.takeObject = function()
                return _tts_mock.make_object({ guid = "never" })
            end
            _tts_mock.wait_time_defer(true)

            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Alpha", dest = "hand" } })
            -- The player plays it while the take is still out.
            State.players.player1.hand = {}
            table.insert(State.players.player1.discard, "Alpha")
            local lines = capture_prints()

            _tts_mock.wait_time_step()

            assert.are.equal(
                0,
                count_in(State.players.player1.deck, "Alpha"),
                "the card is in the discard; putting it back on the deck as well MINTS a copy"
            )
            assert.are.same({ "Alpha" }, State.players.player1.discard, "and the discard is left alone")
            assert.is_true(
                any_line_matches(lines, "no longer in"),
                "and the engine says it could not restore the card, rather than pretending it did"
            )
        end)

        it("still fires on_done when the terminal repair itself throws (I-2)", function()
            -- 🔴 THE TERMINAL IS INSIDE THE FIRST TAKE'S pcall. A throw there is
            -- swallowed with `settled` already latched, so `report()` never runs,
            -- on_done fires ZERO times and NOTHING is printed -- the exact shape
            -- the sibling documents and defends with `pcall(final_shuffle)`.
            -- G2: pcall catches throws, not silence.
            install_deck({ "Alpha" })
            logically_move("Ghost", "hand")
            local real_put = Phases._put_on_top
            finally(function()
                Phases._put_on_top = real_put
            end)
            Phases._put_on_top = function()
                error("no seat for that player_key")
            end

            local calls = 0
            assert.has_no.errors(function()
                Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Ghost", dest = "hand" } }, function()
                    calls = calls + 1
                end)
            end)

            assert.are.equal(1, calls, "a caller owning a completion contract freezes the game otherwise")
        end)

        it("names an empty card name as such, not as an unknown destination (M-6a)", function()
            install_deck({ "Alpha" })

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "", dest = "hand" } }, function(results)
                got = results
            end)

            assert.is_false(got[1].ok)
            assert.are.equal("no card name", got[1].reason, "'hand' is a perfectly good destination")
        end)

        it("says ANSWERED TWICE when a taker calls back twice with no backstop (M-6b)", function()
            -- A double callback and a late callback are different faults and need
            -- different words: "came back after the timeout" sends the reader
            -- looking for a timeout that never armed.
            install_deck({ "Alpha" })
            logically_move("Alpha", "hand")
            local real_take = Bridge.take_deck_card_to_hand
            finally(function()
                Bridge.take_deck_card_to_hand = real_take
            end)
            Bridge.take_deck_card_to_hand = function(_, _, cb)
                cb(true, nil, "twice01")
                cb(true, nil, "twice01")
            end
            local lines = capture_prints()

            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Alpha", dest = "hand" } })

            assert.is_true(any_line_matches(lines, "answered twice"))
            assert.is_false(any_line_matches(lines, "after the timeout"), "no backstop ever armed")
        end)

        it("beacons when a destination's primitive is not loaded at all (M-7)", function()
            -- A success report for a no-op is the one thing every other arm here
            -- refuses to do silently.
            install_deck({ "Alpha" })
            logically_move("Alpha", "banish")
            local real_take = Bridge.take_deck_card_to_banish
            finally(function()
                Bridge.take_deck_card_to_banish = real_take
            end)
            Bridge.take_deck_card_to_banish = nil
            local lines = capture_prints()

            local got
            Phases.mirror_deck_takes_no_shuffle("player1", { { name = "Alpha", dest = "banish" } }, function(results)
                got = results
            end)

            assert.is_true(got[1].ok, "no primitive is the headless case, not a divergence")
            assert.is_true(any_line_matches(lines, "banish"), "but it must not be silent about moving nothing")
        end)
    end)

    -- =========================================================
    -- S41: Phases.mirror_deck_keep_and_banish -- the Choice of Brutality
    -- shape, mapped onto the ordered mirror above.
    -- =========================================================

    describe("Phases.mirror_deck_keep_and_banish (S41 CA-49)", function()
        it("keeps one card and banishes the other, in peek order", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            Phases._remove_from_deck("player1", "Alpha")
            Phases._remove_from_deck("player1", "Bravo")
            table.insert(State.players.player1.hand, "Bravo")
            table.insert(State.players.player1.banish, "Alpha")

            local got
            Phases.mirror_deck_keep_and_banish("player1", { "Alpha", "Bravo" }, "Bravo", "Alpha", function(res)
                got = res
            end)

            assert.are.same({ keep = true, banish = true }, got)
            assert.are.same({ "Charlie" }, physical_names(), "both cards really left the box")
        end)

        it("reports the banish half false when that take is refused", function()
            install_deck({ "Alpha", "Charlie" })
            Phases._remove_from_deck("player1", "Alpha")
            table.insert(State.players.player1.hand, "Alpha")
            table.insert(State.players.player1.banish, "Ghost")

            local got
            Phases.mirror_deck_keep_and_banish("player1", { "Alpha", "Ghost" }, "Alpha", "Ghost", function(res)
                got = res
            end)

            assert.are.same({ keep = true, banish = false }, got)
            assert.are.equal("Ghost", State.players.player1.deck[1], "and the refused card goes back on top")
        end)

        it("keeps the FIRST copy and banishes the SECOND when both peeked cards have the same name", function()
            -- 🔴 THE TITLE CLAIMED AN IDENTITY AND THE ASSERTION MEASURED A
            -- MULTISET. "Both copies left the box" is true of sending both to the
            -- same place, which is the F1 defect this pairing exists to prevent;
            -- only the two DESTINATIONS can tell the difference, so they are what
            -- is asserted. dkc001 is the first row, dkc002 the second.
            install_deck({ "Alpha", "Alpha", "Charlie" })
            Phases._remove_from_deck("player1", "Alpha")
            Phases._remove_from_deck("player1", "Alpha")
            table.insert(State.players.player1.hand, "Alpha")
            table.insert(State.players.player1.banish, "Alpha")

            local got
            Phases.mirror_deck_keep_and_banish("player1", { "Alpha", "Alpha" }, "Alpha", "Alpha", function(res)
                got = res
            end)

            assert.are.same({ keep = true, banish = true }, got)
            assert.are.same({ "Charlie" }, physical_names(), "one copy to the hand, one to the banish")
            local function last_move(guid)
                local found
                for _, c in ipairs(world[guid]._calls or {}) do
                    if c.name == "setPositionSmooth" then
                        found = c.arg
                    end
                end
                return found
            end
            assert.are_not.equal(23, last_move("dkc001").x, "the FIRST copy is the keep -- not the banish pile")
            assert.are.equal(23, last_move("dkc002").x, "and the SECOND is the one banished (BANISH_POSITIONS x)")
        end)
    end)

    -- =========================================================
    -- The three resolvers.
    --
    -- The invariant every one of them is measured against is
    -- ORDER AGREEMENT, not counts. Before S40 Bridge.draw_card
    -- popped the logical deck[1] and separately took the physical
    -- top card, coupled by order and by nothing else; it takes by
    -- NAME now, but the peeks still read position and the resync
    -- rebuilds the engine list from the box, so a count-only
    -- assertion (all the pre-S36 Convoke specs had) still cannot
    -- see the defect.
    -- =========================================================

    local function make_unit(opts)
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    ---🔴 CLOSES ANY ACTIVATION ALREADY OPEN, AND THE OMISSION WAS MEASURED.
    ---`Actions.can_activate` refuses outright while `State.current_activation`
    ---is non-nil (actions.lua:98-100), and `Actions.begin_activation` reports
    ---that refusal by RETURN VALUE rather than by throwing -- so a second
    ---`activate_unit` in one test left the FIRST unit still activating, and the
    ---next `Spells.play_spell` was then refused with "already played a channel
    ---this activation". Nothing errored; the cast simply did not happen.
    ---
    ---That is invisible to any assertion of the form "X was not destroyed" --
    ---a cast that never ran destroys nothing either -- so S38's headline
    ---two-cast test passed while proving nothing. Found by the live in-TTS
    ---probe, not by the mock: both are identical here, and both were green.
    local function activate_unit(unit_id)
        if State.current_activation then
            Actions.end_activation()
        end
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    local function give_spell(player_key, card_name, echo)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = echo or 10
    end

    -- =========================================================
    -- S39 / CA-41: the two Phases wrappers.
    --
    -- Resolvers call `Phases.*`, never `Bridge.*` directly -- the layering S38
    -- established with `shuffle_deck_if_synced`, and the reason is the headless
    -- arm: every one of these has to behave as it did before a physical fixture
    -- existed when there is no deck OBJECT, or a busted-only game turns every
    -- deck-sourced equip into a no-op that still charges its echo.
    -- =========================================================

    describe("S39: Phases.mirror_deck_equip", function()
        local function seed(deck_names)
            _G.CARD_DB["S39 Blade"] =
                { card_type = "attachment", name = "S39 Blade", rank = "basic", echo_cost = 1, skills = {} }
            install_deck(deck_names)
        end

        ---A bearer that has ALREADY equipped `card_name` logically -- the state
        ---this wrapper is contractually called in, because
        ---Bridge._compute_attachment_target derives the dock offset from
        ---`#unit.attachments`.
        ---@param card_name string
        ---@return string unit_id
        local function equipped_bearer(card_name)
            local uid = make_unit({ unit_id = "s39_bearer", owner = "player1" })
            assert.is_true(EffectRegistry.equip_attachment(uid, card_name), "PRECONDITION: the equip landed")
            return uid
        end

        it("takes the card out of the deck box and BINDS its GUID to the attachment", function()
            seed({ "Alpha", "S39 Blade", "Charlie" })
            local uid = equipped_bearer("S39 Blade")

            local ok = Phases.mirror_deck_equip("player1", uid, "S39 Blade", "[S39] test")

            assert.is_true(ok)
            assert.are.equal(0, count_in(physical_names(), "S39 Blade"), "the card really left the deck box")
            assert.are.equal(
                "dkc002",
                EffectRegistry.attachment_guid(State.units[uid], 1),
                "and the docked card is BOUND -- an unbound attachment is a card no later swap or "
                    .. "defeat can move, which is the whole of CA-41's second half"
            )
        end)

        it("reports true and binds NOTHING when there is no physical deck at all", function()
            -- The headless case: with no physical layer the logical equip IS
            -- the state. Refusing here would turn a deck-sourced equip into a
            -- no-op that still charges echo.
            install_no_deck({ "Alpha", "S39 Blade" })
            _G.CARD_DB["S39 Blade"] =
                { card_type = "attachment", name = "S39 Blade", rank = "basic", echo_cost = 1, skills = {} }
            local uid = equipped_bearer("S39 Blade")
            local done = {}

            local ok = Phases.mirror_deck_equip("player1", uid, "S39 Blade", "[S39] headless", function(s)
                table.insert(done, s)
            end)

            assert.is_true(ok)
            assert.are.same({ true }, done, "and the completion still fires, so a caller's tail runs")
            assert.is_nil(EffectRegistry.attachment_guid(State.units[uid], 1))
        end)

        it("reports FALSE, and says so, when the physical take is refused", function()
            seed({ "Alpha", "Charlie" }) -- the item is not in the deck box
            local uid = equipped_bearer("S39 Blade")
            local lines = capture_prints()

            local ok = Phases.mirror_deck_equip("player1", uid, "S39 Blade", "[S39] the take failed")

            assert.is_false(ok)
            assert.is_true(any_line_matches(lines, "[S39] the take failed"), "the caller's own tag names the site")
            assert.is_nil(EffectRegistry.attachment_guid(State.units[uid], 1))
        end)

        it("does NOT bind when the tail of the attachment list is a different card", function()
            -- 🔴 THE REFORGE GUARD, AND IT IS NOT THEORETICAL. "The equip
            -- reported valid" does not prove an entry was appended: a caller
            -- that dropped the equip's own refusal return would otherwise
            -- staple this card's GUID onto an attachment that was ALREADY
            -- there, whose own card is somewhere else on the table -- and the
            -- next defeat or swap flies the wrong card across the board.
            seed({ "Alpha", "S39 Blade", "Charlie" })
            local uid = make_unit({ unit_id = "s39_bearer_tail", owner = "player1" })
            EffectRegistry.equip_attachment(uid, "Great Shield")

            local ok = Phases.mirror_deck_equip("player1", uid, "S39 Blade", "[S39] tail")

            assert.is_false(ok, "the mirror refuses rather than binding the wrong slot")
            assert.is_nil(EffectRegistry.attachment_guid(State.units[uid], 1), "and Great Shield keeps its own")
        end)

        it("fires on_done once the deck box has actually changed, not beside the take", function()
            seed({ "Alpha", "S39 Blade", "Charlie" })
            local uid = equipped_bearer("S39 Blade")
            deferred_callbacks = true
            _tts_mock.wait_time_defer(true)
            local done = {}

            local ok = Phases.mirror_deck_equip("player1", uid, "S39 Blade", "[S39] async", function(s)
                table.insert(done, s)
            end)

            assert.is_true(ok, "the synchronous half already knows the take was issued")
            assert.are.same({}, done, "but the completion waits for TTS")
            fire_parked_callbacks()
            assert.are.same({ true }, done)
        end)
    end)

    describe("S39: Phases.mirror_deck_unequip", function()
        local function seed(deck_names)
            _G.CARD_DB["S39 Greatblade"] =
                { card_type = "attachment", name = "S39 Greatblade", rank = "elite", echo_cost = 2, skills = {} }
            install_deck(deck_names)
        end

        it("puts the docked card back into the deck box", function()
            seed({ "Alpha", "Charlie" })
            local card = table_card("s39_docked", "S39 Greatblade")

            local ok = Phases.mirror_deck_unequip("player1", "s39_u", "S39 Greatblade", "s39_docked")

            assert.is_true(ok)
            assert.are.equal(1, count_in(physical_names(), "S39 Greatblade"), "the card really joined the deck box")
            assert.is_true(made_call(card, "setLock"), "and it was unlocked first -- a locked card ignores the move")
        end)

        it("reports true and moves nothing when there is no physical deck at all", function()
            install_no_deck({ "Alpha" })

            local ok = Phases.mirror_deck_unequip("player1", "s39_u", "S39 Greatblade", "s39_docked")

            assert.is_true(ok, "headless: the engine's list IS the deck")
        end)

        it("reports FALSE, and says UNBOUND specifically, when the attachment carries no GUID", function()
            -- Still the normal state for anything Barter equipped BEFORE this
            -- lands: a two-arg equip binds nothing, so the swapped-out item has
            -- no card to move.
            --
            -- 🔴 THE WORDING IS THE ASSERTION, and a mutation run is why. Delete
            -- this arm and the call falls through to
            -- Bridge.move_attachment_card_to_deck, which refuses a nil GUID
            -- anyway -- so `ok` is false either way and a bare `is_false` here
            -- CANNOT GO RED. What the arm actually buys is the DISTINCTION: an
            -- item that was never bound is a different situation from a move
            -- that failed, the two need different remedies, and only this line
            -- tells the reader which one they are looking at.
            seed({ "Alpha", "Charlie" })
            local lines = capture_prints()

            local ok = Phases.mirror_deck_unequip("player1", "s39_u", "S39 Greatblade", nil)

            assert.is_false(ok)
            assert.is_true(
                any_line_matches(lines, "is not bound to a physical card"),
                "the beacon must name the CAUSE, not just the failure: " .. table.concat(lines, " | ")
            )
            assert.is_true(any_line_matches(lines, "S39 Greatblade"), "and the card that is stranded")
            assert.are.equal(0, count_in(physical_names(), "S39 Greatblade"))
        end)

        it("reports FALSE when the card cannot be found on the table", function()
            seed({ "Alpha", "Charlie" })
            -- STRICT for this example only. The fixture's default falls through
            -- to tts_mock, which fabricates an object for every guid -- so a
            -- 'the card is gone' test written against the default would resolve
            -- a card that does not exist and pass for the wrong reason.
            _G.getObjectFromGUID = function()
                return nil
            end
            local lines = capture_prints()

            local ok = Phases.mirror_deck_unequip("player1", "s39_u", "S39 Greatblade", "s39_ghost")

            assert.is_false(ok)
            assert.is_true(#lines > 0, "a silent failure here is a card leaving the game unannounced")
            assert.are.equal(0, count_in(physical_names(), "S39 Greatblade"))
        end)
    end)

    -- =========================================================
    -- Rewrite Destiny: a logical REORDER with no physical mirror.
    -- =========================================================

    describe("Rewrite Destiny", function()
        local function cast(arrangement)
            local uid = make_unit({ unit_id = "s37_rd_caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Rewrite Destiny", 10)
            Spells.play_spell("player1", "Rewrite Destiny", { arrangement })
        end

        it("both_top_swap swaps the top two on BOTH decks", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })

            cast("both_top_swap")

            assert.are.same({ "Bravo", "Alpha", "Charlie", "Delta" }, State.players.player1.deck)
            assert.are.same(
                State.players.player1.deck,
                physical_names(),
                "engine order and physical order must agree -- the peeks read position and the resync "
                    .. "rebuilds the engine list from the box"
            )
        end)

        it("bottom_first sends the first peeked card to the bottom on BOTH decks", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })

            cast("bottom_first")

            assert.are.same({ "Bravo", "Charlie", "Delta", "Alpha" }, State.players.player1.deck)
            assert.are.same(State.players.player1.deck, physical_names())
        end)

        it("bottom_second sends the second peeked card to the bottom on BOTH decks", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })

            cast("bottom_second")

            assert.are.same({ "Alpha", "Charlie", "Delta", "Bravo" }, State.players.player1.deck)
            assert.are.same(State.players.player1.deck, physical_names())
        end)

        it("both_bottom sends both peeked cards to the bottom, and the two decks agree", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })

            cast("both_bottom")

            local log = State.players.player1.deck
            assert.are.same({ "Charlie", "Delta" }, { log[1], log[2] })
            assert.are.same(multiset({ "Alpha", "Bravo" }), multiset({ log[3], log[4] }))
            assert.are.same(
                log,
                physical_names(),
                "AGREEMENT is the invariant, not a fixed bottom order: the settle step adopts "
                    .. "whichever order the two merges actually landed in"
            )
        end)

        it("both_top leaves both decks exactly as they were", function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })

            cast("both_top")

            assert.are.same({ "Alpha", "Bravo", "Charlie", "Delta" }, State.players.player1.deck)
            assert.are.same(State.players.player1.deck, physical_names())
        end)

        it("touches NEITHER deck when the physical half refuses, and says so", function()
            install_deck({ "Alpha", "Bravo" })
            local lines = capture_prints()

            cast("both_top_swap")

            assert.are.same(
                { "Alpha", "Bravo" },
                State.players.player1.deck,
                "a logical reorder paired with a refused physical half is a PERMANENT desync -- "
                    .. "in the last two cards of a game the card becomes a printed no-op instead"
            )
            assert.are.same(State.players.player1.deck, physical_names())
            assert.is_true(any_line_matches(lines, "Rewrite Destiny"), "and the seat is told why")
        end)

        it("still reorders logically when there is no physical deck at all", function()
            install_no_deck({ "Alpha", "Bravo", "Charlie", "Delta" })

            cast("both_top_swap")

            assert.are.same(
                { "Bravo", "Alpha", "Charlie", "Delta" },
                State.players.player1.deck,
                "the headless case must not degrade to a no-op that still charges echo"
            )
        end)
    end)

    -- =========================================================
    -- Echo of Sarstan: the take must COMPLETE before the free cast.
    -- =========================================================

    describe("Echo of Sarstan", function()
        local function play_echo(card_name, on_done)
            SpellsSwift.resolve_swift_effect(
                Spells.DEFINITIONS["Echo of Sarstan"],
                "Echo of Sarstan",
                { card_name },
                "player1",
                nil,
                on_done or function() end
            )
        end

        it("takes the tutored card out of the PHYSICAL deck", function()
            install_deck({ "Alpha", "Ward of Valcaris", "Charlie" })

            play_echo("Ward of Valcaris")

            assert.are.equal(
                0,
                count_in(physical_names(), "Ward of Valcaris"),
                "the physical card must leave the deck box, not only the engine's list"
            )
        end)

        it("does not let a later shuffle re-mint the tutored card", function()
            install_deck({ "Alpha", "Ward of Valcaris", "Charlie" })

            play_echo("Ward of Valcaris")
            Bridge.shuffle_deck("player1")

            local copies = count_in(State.players.player1.deck, "Ward of Valcaris")
                + count_in(State.players.player1.hand, "Ward of Valcaris")
                + count_in(State.players.player1.discard, "Ward of Valcaris")
            assert.are.equal(1, copies, "exactly one copy across deck, hand and discard")
        end)

        it("does NOT cast the card when the physical take failed", function()
            -- Logically present, physically absent: the deck EXISTS and cannot
            -- yield the card, which is a real divergence rather than the
            -- headless case.
            install_deck({ "Alpha", "Bravo", "Charlie" })
            table.insert(State.players.player1.deck, "Ward of Valcaris")
            local casts = 0
            local real_play = Spells.play_spell
            local real_check = Spells.can_play_spell
            finally(function()
                Spells.play_spell = real_play
                Spells.can_play_spell = real_check
            end)
            Spells.play_spell = function(...)
                casts = casts + 1
                return real_play(...)
            end
            -- 🔴 THE STUB IS WHAT MAKES THIS TEST ABLE TO GO RED, and without it
            -- this was theatre. `cast_for_free` returns at its own
            -- `can_play_spell` check long before reaching `play_spell`: the
            -- mirror's repair() has already pulled the card out of hand, so the
            -- cast is refused for a DIFFERENT reason and `casts == 0` holds
            -- whether or not the gate exists. Measured by mutation: deleting the
            -- `if not took` gate entirely left the whole suite green. Forcing the
            -- legality check to pass leaves the gate as the only thing that can
            -- stop the cast.
            Spells.can_play_spell = function()
                return { valid = true }
            end
            local lines = capture_prints()

            play_echo("Ward of Valcaris")

            assert.are.equal(
                0,
                casts,
                "repair() has already put the card back and pulled it out of hand -- "
                    .. "casting it would play a card the player does not hold"
            )
            assert.are.equal(0, count_in(State.players.player1.hand, "Ward of Valcaris"))
            assert.is_true(
                any_line_matches(lines, "search could not be completed"),
                "and the seat is told the search failed and the echo is spent"
            )
            assert.is_false(
                any_line_matches(lines, " reveals "),
                "and the card's name is NOT announced -- the player never received it, so revealing "
                    .. "it would leak hidden information because of an engine fault"
            )
        end)

        it("still completes the swift when the free cast itself throws", function()
            -- 🔴 REGRESSION GUARD FOR THE FIX ITSELF. Moving the cast into the
            -- mirror's completion callback put it INSIDE `step`'s own pcall
            -- (phases.lua), which swallows a throw -- so a throwing cast would
            -- silently skip finish_swift, leaving the resolution stack pushed,
            -- the Echo card never leaving hand and on_spell_resolved never
            -- firing. Before the fix the throw propagated to the drain instead.
            -- A freeze is the one failure this contract exists to prevent (G1).
            install_deck({ "Alpha", "Ward of Valcaris", "Charlie" })
            local real_check = Spells.can_play_spell
            finally(function()
                Spells.can_play_spell = real_check
            end)
            Spells.can_play_spell = function()
                error("S37: the free cast blew up")
            end
            local done = 0

            play_echo("Ward of Valcaris", function()
                done = done + 1
            end)

            assert.are.equal(1, done, "a swift that never completes freezes the resolution stack (G1)")
        end)

        it("still completes the swift exactly once when the physical take failed", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            table.insert(State.players.player1.deck, "Ward of Valcaris")
            local done = 0

            play_echo("Ward of Valcaris", function()
                done = done + 1
            end)

            assert.are.equal(1, done, "a swift that never completes freezes the resolution stack (G1)")
        end)
    end)

    -- =========================================================
    -- Call to Arms: one trailing shuffle serving three situations.
    -- =========================================================

    describe("Call to Arms", function()
        local function seed(deck_names)
            _G.CARD_DB["S37 Filler"] = { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} }
            _G.CARD_DB["S37 Blade"] = { card_type = "attachment", skills = {}, echo_cost = 1 }
            install_deck(deck_names)
            local uid = make_unit({ unit_id = "s37_cta_caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Call to Arms", 10)
        end

        it("the HAND branch takes the item out of the physical deck", function()
            seed({ "S37 Filler", "S37 Blade", "Alpha" })

            Spells.play_spell("player1", "Call to Arms", { "hand" })

            assert.are.equal(1, count_in(State.players.player1.hand, "S37 Blade"), "the item reaches the hand")
            assert.are.equal(0, count_in(physical_names(), "S37 Blade"), "and leaves the deck box")
            assert.are.same(multiset(State.players.player1.deck), multiset(physical_names()))
        end)

        it("the HAND branch survives a later shuffle without re-minting the item", function()
            seed({ "S37 Filler", "S37 Blade", "Alpha" })

            Spells.play_spell("player1", "Call to Arms", { "hand" })
            Bridge.shuffle_deck("player1")

            local copies = count_in(State.players.player1.deck, "S37 Blade")
                + count_in(State.players.player1.hand, "S37 Blade")
            assert.are.equal(1, copies)
        end)

        it("the NO-ITEM branch shuffles the PHYSICAL deck, not just the engine's list", function()
            seed({ "S37 Filler", "Alpha", "Bravo" })

            Spells.play_spell("player1", "Call to Arms", { "hand" })

            assert.are.equal(
                1,
                shuffles,
                "the revealed cards never physically moved, so a logical Fisher-Yates here IS the desync"
            )
            assert.are.same(multiset(State.players.player1.deck), multiset(physical_names()))
            assert.are.same(
                State.players.player1.deck,
                physical_names(),
                "and after a resync the two orders must be identical, not merely the same multiset"
            )
        end)

        it("the EQUIP branch takes the item out of the deck box and BINDS its card", function()
            -- ⚠️ REWRITTEN BY S39, AND THE OLD SHAPE IS WORTH RECORDING. This
            -- used to assert that the resync put a PHANTOM copy back into the
            -- engine's deck, that `Phases.shuffle_deck_after_take` dropped it,
            -- and that a warning containing "still in" was printed on every
            -- single cast. All three were consequences of CA-41: the card never
            -- physically left the box. It does now.
            seed({ "S37 Filler", "S37 Blade", "Alpha" })
            local ally = make_unit({ unit_id = "s37_cta_ally", owner = "player1" })
            local lines = capture_prints()

            Spells.play_spell("player1", "Call to Arms", { "play", ally })

            assert.are.equal("S37 Blade", State.units[ally].attachments[1], "the item is equipped")
            assert.are.equal(0, count_in(physical_names(), "S37 Blade"), "and its card really left the deck box")
            assert.are.equal(0, count_in(State.players.player1.deck, "S37 Blade"))
            assert.are.equal(
                "dkc002",
                EffectRegistry.attachment_guid(State.units[ally], 1),
                "the docked card is BOUND -- an unbound attachment is a card no later swap or defeat " .. "can move"
            )
            assert.is_false(
                any_line_matches(lines, "still in"),
                "and the phantom warning is gone with the phantom: " .. table.concat(lines, " | ")
            )
        end)

        it("the EQUIP branch takes ONE copy out of the deck box, not every copy, when the deck holds two", function()
            -- A playset of two means one copy legitimately stays in the deck.
            -- Under CA-41 this measured `Phases.shuffle_deck_after_take`'s +1
            -- occurrence DELTA; it now measures the take itself, which is the
            -- same question asked of the thing that actually moves.
            seed({ "S37 Filler", "S37 Blade", "Alpha", "S37 Blade" })
            local ally = make_unit({ unit_id = "s37_cta_ally3", owner = "player1" })

            Spells.play_spell("player1", "Call to Arms", { "play", ally })

            assert.are.equal("S37 Blade", State.units[ally].attachments[1])
            assert.are.equal(
                1,
                count_in(State.players.player1.deck, "S37 Blade"),
                "one equipped + one still in the deck = the playset of two; taking both would "
                    .. "destroy a card the player still owns"
            )
            assert.are.equal(1, count_in(physical_names(), "S37 Blade"), "and the deck box agrees")
            assert.are.same(multiset(State.players.player1.deck), multiset(physical_names()))
        end)

        it("CLOSES the equip branch's CA-41 residual: the two decks are the same length", function()
            -- ⚠️ THIS TEST USED TO ASSERT A DEFECT, DELIBERATELY -- "the engine's
            -- list is one entry SHORTER than the deck box" -- and it was pinned
            -- precisely so that CA-41's fix would have a test that CHANGES when
            -- it lands rather than one that quietly keeps passing. This is that
            -- change. The residual mattered because, before S40, Bridge.draw_card
            -- coupled the two lists by INDEX, so from the phantom's position
            -- onward every draw dealt a different card than the engine recorded
            -- (by NAME since S40; the phantom then shows up as a refused shuffle).
            seed({ "S37 Filler", "S37 Blade", "Alpha" })
            local ally = make_unit({ unit_id = "s37_cta_ally4", owner = "player1" })

            Spells.play_spell("player1", "Call to Arms", { "play", ally })

            assert.are.equal(
                #physical_names(),
                #State.players.player1.deck,
                "CA-41 CLOSED: the engine's list and the deck box are the same length again"
            )
            assert.are.equal(
                0,
                count_in(physical_names(), "S37 Blade"),
                "because the equipped card is no longer physically in the deck"
            )
            assert.are.same(multiset(State.players.player1.deck), multiset(physical_names()))
        end)

        it("the EQUIP branch DEGRADES TO HAND when the card cannot be pulled out of the box", function()
            -- 🔴 REVIEW-ROUND FINDING: this branch had ZERO coverage -- deleting
            -- it left the whole suite green. It is the branch that keeps a
            -- refused physical take from leaving the engine claiming an item is
            -- docked while its card is still a face in the deck box, and the
            -- card's own printed alternative ("or add it to your hand") is
            -- exactly where it routes instead.
            seed({ "S37 Filler", "S37 Blade", "Alpha" })
            local ally = make_unit({ unit_id = "s37_cta_ally5", owner = "player1" })
            local real_take = deck.takeObject
            deck.takeObject = function(params)
                if params and params.guid == "dkc002" then
                    return nil -- TTS DECLINES; pcall sees no throw
                end
                return real_take(params)
            end

            Spells.play_spell("player1", "Call to Arms", { "play", ally })

            assert.are.equal(
                0,
                #(State.units[ally].attachments or {}),
                "the ally is NOT left claiming an item whose card never moved"
            )
            -- It degrades to the card's own alternative ("or add it to your
            -- hand") -- and THAT take is refused by the same stub, so
            -- `mirror_deck_takes_to_hand`'s own `repair()` puts it back in the
            -- deck rather than leave the engine holding a card the box still
            -- has. Both halves are the honest outcome, and the invariant that
            -- matters is the one asserted last.
            assert.are.equal(0, count_in(State.players.player1.hand, "S37 Blade"))
            assert.are.equal(
                1,
                count_in(State.players.player1.deck, "S37 Blade"),
                "nothing was destroyed: the item is back where its card still is"
            )
            assert.are.same(
                multiset(State.players.player1.deck),
                multiset(physical_names()),
                "and the two decks agree, which is what both degrades exist to buy"
            )
        end)

        it("the EQUIP branch shuffles the physical deck", function()
            seed({ "S37 Filler", "S37 Blade", "Alpha" })
            local ally = make_unit({ unit_id = "s37_cta_ally2", owner = "player1" })

            Spells.play_spell("player1", "Call to Arms", { "play", ally })

            assert.are.equal(1, shuffles, "the card says shuffle; a logical-only shuffle does not")
        end)
    end)

    -- =========================================================
    -- S38 -- Barter's five refusal arms, and the resync guard
    -- they turned out to need.
    --
    -- 🔴 THE ONE-LINER THAT LOOKED OBVIOUS IS THE ONE THAT DELETES A CARD.
    -- Every earlier CA-44 site converted a bare `Phases._shuffle_deck` into a
    -- `Bridge.shuffle_deck`, because the physical deck is authoritative and the
    -- resync makes the two orders identical again. That is only true while the
    -- two decks AGREE. `_resync_logical_deck_from_physical` (bridge.lua:2093-
    -- 2104) REPLACES the engine's list with the deck box's contents wholesale:
    -- a logical-only entry is DELETED, a physical-only entry is MINTED.
    --
    -- Barter's own terminal (spells.lua, then the untouched CA-41 site)
    -- manufactured BOTH kinds of divergence on every swap -- `returned` entering
    -- the engine's deck while its physical card stayed docked on the ally, and
    -- `item_name` leaving the engine's deck while its physical card stayed a
    -- face inside the box. So converting the five refusal arms naively installed
    -- five executioners for that divergence: swap once, refuse once, and the
    -- swapped-out item is destroyed while the tutored one is duplicated.
    --
    -- ⚠️ S39 CLOSED CA-41, so that producer is gone and the guard now protects a
    -- CLASS rather than one caller (a take in flight, a save/reload, an
    -- unreadable box). The tests below are unchanged in substance because they
    -- SEED the divergence themselves rather than asking Barter to make one --
    -- which is what keeps them meaningful now that Barter no longer does.
    --
    -- Both casts run through the SCRIPTED door, which is also the only door
    -- that reaches these five lines (the picker's slot-1 pile enumeration, its
    -- card_filter, slot 2's owned_allies and its candidate_filter each exclude
    -- one arm). That makes this Stage-3 bot-facing: no human playtest surfaces
    -- it, and these tests are the standing gate.
    --
    -- ⚠️ WHY THE OBVIOUS ASSERTIONS ARE NOT USED. `Phases._shuffle_deck` is an
    -- in-place permutation, so every multiset / `count_in` assertion is green
    -- under BOTH the bug and the fix -- the cannot-go-red pattern. And an order
    -- assertion on a 3-name deck is falsely green 1 time in 6. The two
    -- detectors below are deterministic instead: a SPY on `Phases._shuffle_deck`
    -- (ran 0 times), and a seeded ONE-CARD DIVERGENCE that the naive conversion
    -- visibly destroys or mints.
    -- =========================================================

    describe("S38: Phases.shuffle_deck_if_synced", function()
        it("shuffles the LOGICAL deck when there is no physical deck at all", function()
            install_no_deck({ "Alpha", "Bravo", "Charlie" })
            local logical_shuffles = spy_logical_shuffle()

            local ok = Phases.shuffle_deck_if_synced("player1", "[S38] headless")

            assert.is_true(ok, "with no physical layer the engine's list IS the deck")
            assert.are.equal(1, logical_shuffles(), "so the Fisher-Yates is the whole operation, not a fallback")
            assert.are.same(
                multiset({ "Alpha", "Bravo", "Charlie" }),
                multiset(State.players.player1.deck),
                "and it permutes rather than losing or inventing cards"
            )
        end)

        it("shuffles the PHYSICAL deck when the two agree, and never the logical one", function()
            install_deck({ "Alpha", "Bravo", "Charlie" })
            local logical_shuffles = spy_logical_shuffle()

            local ok = Phases.shuffle_deck_if_synced("player1", "[S38] agreed")

            assert.is_true(ok)
            assert.are.equal(1, shuffles, "the physical deck is the authoritative one when it is readable")
            assert.are.equal(
                0,
                logical_shuffles(),
                "an independent logical Fisher-Yates is exactly the CA-44 desync -- the peeks read "
                    .. "position and the resync rebuilds the engine list from the box"
            )
            assert.are.same(
                State.players.player1.deck,
                physical_names(),
                "and after the resync the two orders are identical, not merely the same multiset"
            )
        end)

        it("refuses, touching neither deck, when the deck box holds a card the engine does not", function()
            -- The MINT direction. Barter's terminal used to produce exactly this
            -- (the tutored item removed from the engine's list while its
            -- physical card stayed a face in the box) until S39 closed CA-41;
            -- the divergence is seeded here rather than cast for, so the guard
            -- is still measured against the shape it exists to refuse.
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta", "Echo", "Foxtrot" })
            table.remove(State.players.player1.deck, 3) -- the engine loses "Charlie"
            local before = copy_list(State.players.player1.deck)
            local physical_before = physical_names()
            local logical_shuffles = spy_logical_shuffle()
            local lines = capture_prints()

            local ok = Phases.shuffle_deck_if_synced("player1", "[S38] the mint direction")

            assert.is_false(ok)
            assert.are.same(
                before,
                State.players.player1.deck,
                "a resync here MINTS 'Charlie' back into the engine's deck while the card it stands for "
                    .. "is docked on a unit -- the card is duplicated, in silence"
            )
            assert.are.same(physical_before, physical_names(), "and the deck box is left alone too")
            assert.are.equal(0, shuffles)
            assert.are.equal(
                0,
                logical_shuffles(),
                "permuting the logical side of an already-divergent pair is strictly worse than doing nothing"
            )
            assert.is_true(any_line_matches(lines, "[S38] the mint direction"), "and the caller is named")
        end)

        it("refuses, touching neither deck, when the engine holds a card the deck box does not", function()
            -- The DESTROY direction, and the other half of the same Barter swap:
            -- `returned` enters the engine's deck while its physical card is
            -- still docked on the ally.
            install_deck({ "Alpha", "Bravo", "Charlie" })
            table.insert(State.players.player1.deck, "S38 Ghost")
            local logical_shuffles = spy_logical_shuffle()
            local lines = capture_prints()

            local ok = Phases.shuffle_deck_if_synced("player1", "[S38] the destroy direction")

            assert.is_false(ok)
            assert.are.equal(
                1,
                count_in(State.players.player1.deck, "S38 Ghost"),
                "a resync here DELETES the card outright -- it is in no deck, no hand and on no unit"
            )
            assert.are.same({ "Alpha", "Bravo", "Charlie", "S38 Ghost" }, State.players.player1.deck)
            assert.are.equal(0, shuffles)
            assert.are.equal(0, logical_shuffles())
            assert.is_true(any_line_matches(lines, "[S38] the destroy direction"))
        end)

        it("refuses on equal COUNTS with different names -- a count check would wave this through", function()
            -- 🔴 THE LOAD-BEARING CASE. Barter's own post-swap residual has EQUAL
            -- counts (one card out, one in), so `Bridge.deck_card_count` alone --
            -- the cheap guard, and the one already in the codebase -- passes the
            -- destruction case straight through to the resync.
            install_deck({ "Alpha", "Bravo", "Charlie" })
            State.players.player1.deck = { "Alpha", "Bravo", "Delta" }
            local logical_shuffles = spy_logical_shuffle()

            local ok = Phases.shuffle_deck_if_synced("player1", "[S38] equal counts")

            assert.is_false(ok, "the guard is a MULTISET check; a count check cannot see this at all")
            assert.are.same({ "Alpha", "Bravo", "Delta" }, State.players.player1.deck)
            assert.are.equal(0, shuffles)
            assert.are.equal(0, logical_shuffles())
        end)

        it(
            "refuses when the deck box RESOLVES but cannot be read -- and says so without claiming a mismatch",
            function()
                -- The gap the review round found: `Bridge.deck_card_names` had no
                -- spec reference at all, so its nil return (no ContainedObjects --
                -- a deck TTS has collapsed to a bare Card) and the arm that consumes
                -- it were both unmeasured. Returning `{}` there instead of nil would
                -- have read as "the deck box is empty" and gone unnoticed.
                --
                -- ⚠️ AND THE WORDING IS ASSERTED, not just the refusal. This arm has
                -- COMPARED NOTHING, so a beacon claiming "engine deck and deck box
                -- do not agree" is a false statement about two decks that may match
                -- perfectly -- exactly the read-fault-vs-real-divergence distinction
                -- bridge.lua's reinsert check already had to learn.
                shuffles = 0
                State.players.player1.deck = { "Alpha", "Bravo", "Charlie" }
                deck = _tts_mock.make_object({
                    guid = "deck_player1",
                    type = "Deck",
                    getData = function()
                        return { Nickname = "collapsed to a single Card" }
                    end,
                    shuffle = function()
                        shuffles = shuffles + 1
                    end,
                })
                Bridge._resolve_deck = function()
                    return deck
                end
                local lines = capture_prints()

                assert.is_nil(Bridge.deck_card_names("player1"), "an unreadable box reports nil, never an empty list")

                local ok = Phases.shuffle_deck_if_synced("player1", "[S38] unreadable")

                assert.is_false(ok)
                assert.are.equal(0, shuffles, "nothing is shuffled on a deck whose contents could not be checked")
                assert.are.same({ "Alpha", "Bravo", "Charlie" }, State.players.player1.deck)
                assert.is_true(any_line_matches(lines, "[S38] unreadable"), "the caller is named")
                assert.is_true(any_line_matches(lines, "could not be compared"), "and the reason is a READ FAILURE")
                assert.is_false(
                    any_line_matches(lines, "do not agree"),
                    "this arm compared nothing, so it must not report a divergence it never measured"
                )
            end
        )

        it("refuses when the ENGINE has no deck list for the player, without claiming a mismatch", function()
            -- Found by the independent mutation verifier: this arm had no cover
            -- at all -- making it shuffle anyway left the whole suite green.
            install_deck({ "Alpha", "Bravo", "Charlie" })
            State.players.player1.deck = nil
            local lines = capture_prints()

            local ok = Phases.shuffle_deck_if_synced("player1", "[S38] no engine deck")

            assert.is_false(ok)
            assert.are.equal(0, shuffles, "there is nothing to compare the deck box against")
            assert.is_true(any_line_matches(lines, "[S38] no engine deck"))
            assert.is_false(
                any_line_matches(lines, "do not agree"),
                "nothing was compared here either, so this arm must not report a divergence"
            )
        end)

        it("never throws when the physical shuffle blows up, and reports failure", function()
            -- G1: reachable from a spell resolver inside a decision callback
            -- running under a continuations drain.
            install_deck({ "Alpha", "Bravo", "Charlie" })
            local real_shuffle = Bridge.shuffle_deck
            finally(function()
                Bridge.shuffle_deck = real_shuffle
            end)
            Bridge.shuffle_deck = function()
                error("S38: the physical shuffle blew up")
            end
            local lines = capture_prints()

            local ok
            local no_throw = pcall(function()
                ok = Phases.shuffle_deck_if_synced("player1", "[S38] thrower")
            end)

            assert.is_true(no_throw, "a throw here unwinds the resolver and strands the prompt")
            assert.is_false(ok, "and the caller is told the shuffle did not happen")
            -- Also from the verifier: the fault arm's WORDING was unasserted, so
            -- it could drift back into claiming the same false divergence the
            -- read-fault test above exists to forbid. The two decks agreed
            -- perfectly here -- the shuffle simply faulted.
            assert.is_true(any_line_matches(lines, "faulted"), "the beacon names a FAULT")
            assert.is_false(
                any_line_matches(lines, "do not agree"),
                "the decks agreed; the shuffle faulted. Reporting a divergence sends the reader hunting "
                    .. "for a card-accounting bug that does not exist"
            )
        end)
    end)

    -- =========================================================
    -- S38: Barter's five refusal arms.
    -- =========================================================

    describe("S38: Barter's refusal arms", function()
        ---Every gate DOWNSTREAM of the one under test is seeded passable, so
        ---deleting the gate under test makes the resolver fall through and
        ---visibly equip. Without that, three of these arms (which print nothing
        ---and leave identical state) would have no way to prove the test entered
        ---the line it is named after.
        local function seed(deck_names)
            _G.CARD_DB["S38 Blade"] =
                { card_type = "attachment", name = "S38 Blade", rank = "basic", echo_cost = 1, skills = {} }
            _G.CARD_DB["S38 Greatblade"] =
                { card_type = "attachment", name = "S38 Greatblade", rank = "elite", echo_cost = 2, skills = {} }
            _G.CARD_DB["S38 Trooper"] =
                { card_type = "unit", name = "S38 Trooper", rank = "basic", echo_cost = 2, hp = 5, skills = {} }
            install_deck(deck_names)
        end

        local function cast_barter(caster_id, targets)
            local uid = make_unit({ unit_id = caster_id, owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Barter", 10)
            local res = Spells.play_spell("player1", "Barter", targets)
            assert.is_true(
                res ~= nil and res.valid == true,
                "PRECONDITION: the cast was ACCEPTED (refused with: "
                    .. tostring(res and res.reason)
                    .. "). A refused cast changes nothing, which satisfies every 'nothing was "
                    .. "destroyed / nothing was shuffled' assertion below vacuously."
            )
            return res
        end

        ---The five arms, each with the state that reaches it, the beacon tag the
        ---helper must print when the decks disagree, and an assertion that
        ---characterises what the arm LEAVES BEHIND.
        ---
        ---⚠️ `identity` DOES NOT, ON ITS OWN, PROVE WHICH ARM RAN, and an
        ---earlier version of this comment claimed it did. Arm 3's is a strict
        ---subset of arms 1 and 2's ("nothing was printed"), so those three
        ---cannot be told apart by it. What proves routing is the DIVERGENCE
        ---loop below, where each arm passes its own beacon tag and the guard
        ---prints it -- for the three silent arms that is the only thing that
        ---does. `identity` catches the other direction: it is what goes red
        ---when the arm's own gate is deleted and the cast falls through and
        ---equips.
        ---S130: Barter equips only "If you do" return "an item you own in play"
        ---(card text), so every arm names a return held by a separate owned unit
        ---(an ELITE item, never moved by a refusal arm) at targets[2].
        local function holder(suffix)
            local h = make_unit({ unit_id = "s38_holder_" .. suffix, owner = "player1" })
            EffectRegistry.equip_attachment(h, "S38 Greatblade")
            return h .. "|S38 Greatblade"
        end

        local ARMS = {
            {
                label = "the named card is not in the deck",
                tag = "not in your deck",
                deck = { "Alpha", "Bravo", "Charlie" },
                ---@return table targets, string bearer
                build = function(suffix)
                    local ally = make_unit({ unit_id = "s38_ally_" .. suffix, owner = "player1" })
                    return { "S38 Blade", holder(suffix), ally }, ally
                end,
                identity = function(bearer, lines)
                    assert.are.equal(
                        0,
                        #(State.units[bearer].attachments or {}),
                        "ENTERED THE not-in-deck ARM: deleting its gate falls through and equips"
                    )
                    assert.are.equal(0, #lines, "and this arm is silent -- nothing is printed at all")
                end,
            },
            {
                label = "the named card is not an item",
                tag = "not an item",
                deck = { "Alpha", "S38 Trooper", "Charlie" },
                build = function(suffix)
                    local ally = make_unit({ unit_id = "s38_ally_" .. suffix, owner = "player1" })
                    return { "S38 Trooper", holder(suffix), ally }, ally
                end,
                identity = function(bearer, lines)
                    assert.are.equal(
                        0,
                        #(State.units[bearer].attachments or {}),
                        "ENTERED THE not-an-item ARM: EffectRegistry.equip_attachment does NOT reject a "
                            .. "non-attachment card_type (registry.lua:794-823 files it as an item), so "
                            .. "deleting this gate really does dock a unit card on the ally"
                    )
                    assert.are.equal(0, #lines)
                end,
            },
            {
                label = "there is no such ally",
                tag = "no such ally",
                deck = { "Alpha", "S38 Blade", "Charlie" },
                build = function(suffix)
                    return { "S38 Blade", holder(suffix), "s38_no_such_unit" }, nil
                end,
                identity = function(_, lines)
                    assert.are.equal(
                        0,
                        #lines,
                        "ENTERED THE no-such-ally ARM: it is silent, and deleting its gate indexes a nil "
                            .. "unit one line later"
                    )
                end,
            },
            {
                label = "the ally belongs to the opponent",
                tag = "not yours",
                deck = { "Alpha", "S38 Blade", "Charlie" },
                build = function(suffix)
                    local enemy = make_unit({ unit_id = "s38_enemy_" .. suffix, owner = "player2" })
                    return { "S38 Blade", holder(suffix), enemy }, enemy
                end,
                identity = function(bearer, lines)
                    assert.are.equal(
                        0,
                        #(State.units[bearer].attachments or {}),
                        "ENTERED THE not-your-ally ARM: this is the gate that stops the scripted door "
                            .. "docking the caster's own deck item onto an OPPONENT's unit"
                    )
                    assert.is_true(any_line_matches(lines, "is not your ally"), "and the scripted caller is told why")
                end,
            },
            {
                label = "the bearer cannot take the item",
                tag = "cannot take",
                deck = { "Alpha", "S38 Greatblade", "Charlie" },
                build = function(suffix)
                    local ally = make_unit({ unit_id = "s38_ally_" .. suffix, owner = "player1" })
                    EffectRegistry.equip_attachment(ally, "S38 Blade")
                    return { "S38 Greatblade", holder(suffix), ally }, ally
                end,
                identity = function(bearer, lines)
                    assert.are.same(
                        { "S38 Blade" },
                        State.units[bearer].attachments,
                        "ENTERED THE plan-refused ARM: the bearer keeps its own item and takes nothing"
                    )
                    assert.is_true(
                        any_line_matches(lines, "it stays in your deck"),
                        "MATCHED ON THE FULL PHRASE, never on a generic 'cannot equip': "
                            .. "s31_card_name_defs_spec.lua:1380-1390 measured that the generic wording ALSO "
                            .. "matches the equip-refusal rollback, which exits through the untouched terminal"
                    )
                end,
            },
        }

        for i, arm in ipairs(ARMS) do
            it("shuffles the PHYSICAL deck, never the logical one, when " .. arm.label, function()
                seed(arm.deck)
                local targets, bearer = arm.build("sync" .. i)
                local logical_shuffles = spy_logical_shuffle()
                local lines = capture_prints()

                cast_barter("s38_caster_sync" .. i, targets)

                assert.are.equal(
                    0,
                    logical_shuffles(),
                    "a bare Phases._shuffle_deck here IS CA-44: nothing left the deck, so the two orders "
                        .. "were still identical and the Fisher-Yates is what breaks them apart"
                )
                assert.are.equal(1, shuffles, "the card prints 'Shuffle your deck', so the deck box really shuffles")
                assert.are.same(
                    State.players.player1.deck,
                    physical_names(),
                    "and the resync leaves the two orders identical"
                )
                -- S193 (online fix 6.6): every cast now prints "<Seat> casts <Card>.";
                -- that public line is not the arm speaking, so it is left out here.
                -- S235: nor is Barter's public reveal ("[Barter] <Seat> reveals <item> from the deck.").
                local arm_lines = {}
                for _, l in ipairs(lines) do
                    if not string.find(l, " casts ", 1, true) and not string.find(l, " reveals ", 1, true) then
                        arm_lines[#arm_lines + 1] = l
                    end
                end
                arm.identity(bearer, arm_lines)
            end)
        end

        for i, arm in ipairs(ARMS) do
            it("SKIPS the shuffle, and names itself, when the decks disagree and " .. arm.label, function()
                -- 🔴 THE SEED SUBSTITUTES, IT DOES NOT APPEND, AND THAT IS WHAT
                -- MAKES THESE FIVE TESTS ABOUT THE CHANGE. An append gives 4
                -- names vs 3, which the guard rejects on its cheap
                -- `#logical ~= #physical` arm -- so all five would stay green
                -- against a guard built on the already-existing
                -- `Bridge.deck_card_count`, and the multiset walk this change
                -- exists for would go unexercised by every one of them.
                -- Replacing index 1 (always "Alpha", never the card the cast
                -- names) diverges the decks in BOTH directions at EQUAL TOTALS:
                -- the engine lists a card the box lacks AND the box holds one
                -- the engine lacks, which is Barter's own post-swap residual and
                -- the only shape a count check cannot see.
                seed(arm.deck)
                local targets, bearer = arm.build("div" .. i)
                State.players.player1.deck[1] = "S38 Ghost"
                local expected = copy_list(State.players.player1.deck)
                local physical_before = physical_names()
                local logical_shuffles = spy_logical_shuffle()
                local lines = capture_prints()

                cast_barter("s38_caster_div" .. i, targets)

                assert.are.equal(
                    1,
                    count_in(State.players.player1.deck, "S38 Ghost"),
                    "the naive conversion resyncs from the deck box and DESTROYS this card outright"
                )
                assert.are.same(expected, State.players.player1.deck, "the engine's deck is left exactly as it was")
                assert.are.same(physical_before, physical_names(), "and so is the deck box")
                assert.are.equal(0, shuffles)
                assert.are.equal(0, logical_shuffles())
                assert.is_true(
                    any_line_matches(lines, arm.tag),
                    "the beacon names THIS arm ('"
                        .. arm.tag
                        .. "'), so five silent-looking arms stay "
                        .. "tellable apart from each other"
                )
                if bearer then
                    assert.is_true(State.units[bearer] ~= nil)
                end
            end)
        end

        it("still equips when nothing refuses -- so 'refused everything' cannot satisfy the set", function()
            -- 🔴 THE ANTI-VACUITY CONTROL, and it is what makes the spy above
            -- mean anything: this cast reaches Barter's TERMINAL, and a spy that
            -- could never count is not a detector. What it counts changed with
            -- S39: the terminal used to be the engine's last BARE
            -- `Phases._shuffle_deck` (so this read 1), because the two CA-41
            -- sites diverged the decks and a resync would have destroyed the
            -- swapped-out item. Both sites now move the real cards, so the
            -- terminal is a guarded PHYSICAL shuffle and the logical one must
            -- never run at all.
            seed({ "Alpha", "S38 Blade", "Charlie" })
            local ally = make_unit({ unit_id = "s38_ally_ok", owner = "player1" })
            -- S130: the equip needs a return (Barter card text "If you do").
            local gb_card = table_card("s38_gb_card_ok", "S38 Greatblade")
            assert.is_true(EffectRegistry.equip_attachment(ally, "S38 Greatblade", gb_card.getGUID()))
            local logical_shuffles = spy_logical_shuffle()

            cast_barter("s38_caster_ok", { "S38 Blade", ally .. "|S38 Greatblade", ally })

            assert.are.same({ "S38 Blade" }, State.units[ally].attachments, "the ally really equips the tutored item")
            assert.are.equal(
                0,
                logical_shuffles(),
                "if this ever reads non-zero the bare terminal is back, and with it the order desync "
                    .. "Bridge.draw_card turns into a wrong card on every draw"
            )
            assert.are.equal(1, shuffles, "the deck box shuffles instead -- the card says to")
        end)

        it("keeps the decks in agreement across a swap, so a later Barter can still shuffle", function()
            -- 🔴 THE S38 HEADLINE, INVERTED BY S39, AND THE INVERSION IS THE
            -- POINT. Written against CA-41 this test asserted that cast 1 left
            -- the decks divergent in BOTH directions at equal totals -- the
            -- returned item in the engine's deck ONLY, the tutored one in the
            -- box ONLY -- and that cast 2 therefore had to SKIP its shuffle to
            -- avoid a resync that would destroy one card and mint the other.
            --
            -- Both cards now move for real, so there is no divergence for the
            -- refusal to be protected from, and the guard it goes through waves
            -- it straight past. The destruction assertions are kept, worded the
            -- same way: they are still the thing that must never happen.
            seed({ "Alpha", "S38 Blade", "Charlie", "Delta" })
            local ally = make_unit({ unit_id = "s38_swap_ally", owner = "player1" })
            local gb_card = table_card("s38_gb_card", "S38 Greatblade")
            assert.is_true(EffectRegistry.equip_attachment(ally, "S38 Greatblade", gb_card.getGUID()))

            -- S130: the return is named (Barter card text "You may return").
            cast_barter("s38_swap_caster", { "S38 Blade", ally .. "|S38 Greatblade", ally })

            assert.are.same({ "S38 Blade" }, State.units[ally].attachments, "PRECONDITION: the swap really happened")
            assert.are.equal(
                1,
                count_in(State.players.player1.deck, "S38 Greatblade"),
                "PRECONDITION: the returned item is in the engine's deck"
            )
            assert.are.equal(
                1,
                count_in(physical_names(), "S38 Greatblade"),
                "PRECONDITION: and in the deck box too -- that is CA-41 closed"
            )
            assert.are.same(multiset(State.players.player1.deck), multiset(physical_names()))

            shuffles = 0
            cast_barter("s38_swap_caster2", { "S38 Not In Deck", ally })

            assert.are.equal(
                1,
                count_in(State.players.player1.deck, "S38 Greatblade"),
                "DESTROYED: the swapped-out item is in no deck, no hand and on no unit"
            )
            assert.are.equal(
                0,
                count_in(State.players.player1.deck, "S38 Blade"),
                "DUPLICATED: the equipped item is back in the engine's deck while it is docked on the ally"
            )
            assert.are.same({ "S38 Blade" }, State.units[ally].attachments)
            assert.are.equal(
                1,
                shuffles,
                "and the refusal SHUFFLES now, because the two decks agree -- under CA-41 the same "
                    .. "cast had to skip it or destroy a card"
            )
        end)
    end)

    -- =========================================================
    -- S39 / CA-41: Barter's swap moves BOTH real cards.
    --
    -- 🔴 THE HEADLINE IS ONE SENTENCE: after a swap the engine's deck and the
    -- deck box hold the SAME CARDS, so `Phases.shuffle_deck_if_synced`
    -- shuffles instead of refusing. Every S38 test in this file was written
    -- against the opposite -- a divergence in BOTH directions at equal totals
    -- -- and the two that PINNED it are rewritten above rather than deleted,
    -- so the closure is visible in the diff rather than implied.
    -- =========================================================

    describe("S39: Barter's swap moves both real cards", function()
        local function seed(deck_names)
            _G.CARD_DB["S39B Blade"] =
                { card_type = "attachment", name = "S39B Blade", rank = "basic", echo_cost = 1, skills = {} }
            _G.CARD_DB["S39B Greatblade"] =
                { card_type = "attachment", name = "S39B Greatblade", rank = "elite", echo_cost = 2, skills = {} }
            install_deck(deck_names)
        end

        local function cast_barter(caster_id, targets)
            local uid = make_unit({ unit_id = caster_id, owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Barter", 10)
            local res = Spells.play_spell("player1", "Barter", targets)
            assert.is_true(
                res ~= nil and res.valid == true,
                "PRECONDITION: the cast was ACCEPTED (refused with: "
                    .. tostring(res and res.reason)
                    .. "). A refused cast changes nothing, which satisfies every assertion below vacuously."
            )
            return res
        end

        ---An ally already wearing `item`, with that item's PHYSICAL card on the
        ---table and BOUND -- which is what the ordinary in-game equip produces
        ---(phases.lua's drop handler passes the card_guid) and what a swap needs
        ---in order to have something to move.
        ---@return string unit_id
        ---@return table card
        local function bearer_wearing(uid_name, item, guid)
            local ally = make_unit({ unit_id = uid_name, owner = "player1" })
            local card = table_card(guid, item)
            assert.is_true(EffectRegistry.equip_attachment(ally, item, guid), "PRECONDITION: the bearer is wearing it")
            return ally, card
        end

        it("leaves the engine deck and the deck box in agreement -- the whole point of CA-41", function()
            seed({ "Alpha", "S39B Blade", "Charlie", "Delta" })
            local ally = bearer_wearing("s39b_ally", "S39B Greatblade", "gb_card")

            cast_barter("s39b_caster", { "S39B Blade", ally .. "|S39B Greatblade", ally })

            assert.are.same({ "S39B Blade" }, State.units[ally].attachments, "PRECONDITION: the swap really happened")
            assert.are.same(
                multiset(State.players.player1.deck),
                multiset(physical_names()),
                "the two decks hold the same cards -- before S39 they disagreed in BOTH directions at "
                    .. "equal totals, and the next resync deleted one card and minted the other"
            )
            assert.are.equal(4, #State.players.player1.deck, "3 left over + the swapped-out item")
        end)

        it("binds the tutored card's GUID, so a later swap or defeat can move it", function()
            seed({ "Alpha", "S39B Blade", "Charlie", "Delta" })
            local ally = bearer_wearing("s39b_ally_bind", "S39B Greatblade", "gb_card")

            cast_barter("s39b_caster_bind", { "S39B Blade", ally .. "|S39B Greatblade", ally })

            assert.are.equal(
                "dkc002",
                EffectRegistry.attachment_guid(State.units[ally], 1),
                "an unbound attachment is a card nothing can ever move again -- the deploy swap's "
                    .. "physical loop SKIPS unbound entries"
            )
        end)

        it("puts the swapped-out card physically back into the deck box", function()
            seed({ "Alpha", "S39B Blade", "Charlie", "Delta" })
            local ally = bearer_wearing("s39b_ally_back", "S39B Greatblade", "gb_card")

            cast_barter("s39b_caster_back", { "S39B Blade", ally .. "|S39B Greatblade", ally })

            assert.are.equal(
                1,
                count_in(physical_names(), "S39B Greatblade"),
                "before S39 its card stayed docked under a unit that no longer carried it, and the "
                    .. "next resync DELETED it from the game"
            )
            assert.are.equal(1, count_in(State.players.player1.deck, "S39B Greatblade"))
        end)

        it("runs the terminal shuffle instead of refusing it, and never the logical one", function()
            seed({ "Alpha", "S39B Blade", "Charlie", "Delta" })
            local ally = bearer_wearing("s39b_ally_shuf", "S39B Greatblade", "gb_card")
            local logical_shuffles = spy_logical_shuffle()

            cast_barter("s39b_caster_shuf", { "S39B Blade", ally .. "|S39B Greatblade", ally })

            assert.are.equal(
                0,
                logical_shuffles(),
                "barter's own last bare Phases._shuffle_deck is gone -- a logical Fisher-Yates "
                    .. "here throws away the agreement the two physical moves just bought"
            )
            assert.are.equal(1, shuffles, "and the deck box really shuffles, because the card says so")
        end)

        it("returns NOTHING: nothing is equipped, and the revealed card stays in both decks", function()
            -- S130 (amended): the S31 no-return equip is gone. July 2026 FAQ p16,
            -- BARTER: "If I do not return an item ... do I reshuffle the revealed
            -- item into my deck? A: Yes." -- and the card equips only "If you do".
            seed({ "Alpha", "S39B Blade", "Charlie", "Delta" })
            local ally = make_unit({ unit_id = "s39b_ally_room", owner = "player1" })

            cast_barter("s39b_caster_room", { "S39B Blade", "none" })

            assert.are.same({}, State.units[ally].attachments)
            assert.are.equal(1, count_in(physical_names(), "S39B Blade"), "its card stays in the box")
            assert.are.same(multiset(State.players.player1.deck), multiset(physical_names()))
            assert.are.equal(1, shuffles, "and the deck is shuffled")
        end)

        it("ABORTS, and keeps the decks in agreement, when the swapped-out card cannot go back", function()
            -- 🔴 THE RULING, MEASURED. Proceeding logically here is precisely
            -- CA-41: the item would be in the engine's deck while its card
            -- stayed docked, and the next resync would delete it.
            seed({ "Alpha", "S39B Blade", "Charlie", "Delta" })
            local ally = bearer_wearing("s39b_ally_stuck", "S39B Greatblade", "gb_card")
            deck.putObject = function() end -- the deck box swallows the merge
            local before_logical = copy_list(State.players.player1.deck)
            local before_physical = physical_names()

            cast_barter("s39b_caster_stuck", { "S39B Blade", ally .. "|S39B Greatblade", ally })

            assert.are.same(
                { "S39B Greatblade" },
                State.units[ally].attachments,
                "the board is exactly as the cast found it"
            )
            assert.are.equal(
                "gb_card",
                EffectRegistry.attachment_guid(State.units[ally], 1),
                "and the re-equip is THREE-ARG: a two-arg restore leaves a previously bound item "
                    .. "unbound for the rest of the game"
            )
            -- ⚠️ MULTISETS, NOT ORDERS. The abort still SHUFFLES -- the card
            -- printed "Shuffle your deck" and the two decks still agree, so
            -- there is nothing to refuse -- and the physical shuffle's resync
            -- rewrites the engine's list in the box's new order. What must not
            -- change is WHICH CARDS each side holds.
            assert.are.same(multiset(before_logical), multiset(State.players.player1.deck))
            assert.are.same(multiset(before_physical), multiset(physical_names()))
            assert.are.same(multiset(State.players.player1.deck), multiset(physical_names()))
            assert.are.equal(1, shuffles, "and the shuffle the card printed still happens")
        end)

        it("ABORTS, and keeps the decks in agreement, when the tutored card cannot come out", function()
            seed({ "Alpha", "S39B Blade", "Charlie", "Delta" })
            local ally = bearer_wearing("s39b_ally_notake", "S39B Greatblade", "gb_card")
            local real_take = deck.takeObject
            deck.takeObject = function(params)
                -- TTS DECLINES by returning nil; pcall reports a throw, not a
                -- decline, which is how S37 shipped four primitives that
                -- reported success on a silent no-op.
                if params and params.guid == "dkc002" then
                    return nil
                end
                return real_take(params)
            end

            cast_barter("s39b_caster_notake", { "S39B Blade", ally .. "|S39B Greatblade", ally })

            assert.are.equal(
                0,
                count_in(State.units[ally].attachments or {}, "S39B Blade"),
                "the tutored item is NOT worn -- its card never left the box"
            )
            assert.are.equal(
                1,
                count_in(State.players.player1.deck, "S39B Blade"),
                "and it is still in the engine's deck: nothing left the game"
            )
            -- 🔴 AND THE BEARER IS PUT BACK. This arm used to print "the swap is
            -- off" while leaving the ally holding NOTHING -- its own item
            -- already in the deck and the tutored one refused -- so the sentence
            -- was false and the cast was purely destructive. Review round; the
            -- two abort arms run the same rollback now.
            assert.are.same(
                { "S39B Greatblade" },
                State.units[ally].attachments,
                "the bearer keeps its own item, which is what 'the swap is off' means"
            )
            assert.are.equal(
                "gb_card",
                EffectRegistry.attachment_guid(State.units[ally], 1),
                "still bound, via the three-arg restore"
            )
            assert.are.same(
                multiset(State.players.player1.deck),
                multiset(physical_names()),
                "which is the property the whole abort exists to buy"
            )
            -- Same review-round finding as the rollback arm above: without this
            -- the `settle()` on this path is deletable and nothing goes red.
            assert.are.equal(1, shuffles, "and the abort still shuffles")
        end)

        it("re-binds the swapped item's GUID when the registry refuses the tutored equip", function()
            -- 🔴 AN UNTAGGED SIBLING DEFECT, FIXED HERE BECAUSE THIS CHANGE IS
            -- WHAT MAKES THE GUID AVAILABLE. The rollback re-equipped `returned`
            -- TWO-ARG, 31 lines after the unequip that had just handed its GUID
            -- back -- so a Barter rollback left a previously bound item unbound,
            -- and the deploy swap's physical loop then skipped it.
            --
            -- Reached at the registry seam, the way s31_card_name_defs_spec.lua
            -- does: a bearer at its item cap cannot be refused by the swap arm,
            -- because the unequip one statement above is what frees the slot.
            seed({ "Alpha", "S39B Blade", "Charlie", "Delta" })
            local ally = bearer_wearing("s39b_ally_roll", "S39B Greatblade", "gb_card")
            local real_equip = EffectRegistry.equip_attachment
            EffectRegistry.equip_attachment = function(uid, name, guid)
                if name == "S39B Blade" then
                    return false, "refused by the fixture"
                end
                return real_equip(uid, name, guid)
            end

            cast_barter("s39b_caster_roll", { "S39B Blade", ally .. "|S39B Greatblade", ally })

            assert.are.same({ "S39B Greatblade" }, State.units[ally].attachments, "the bearer gets its own item back")
            assert.are.equal(
                "gb_card",
                EffectRegistry.attachment_guid(State.units[ally], 1),
                "AND IT IS STILL BOUND -- that is the sibling defect"
            )
            assert.are.equal(
                1,
                count_in(State.players.player1.deck, "S39B Blade"),
                "the tutored card goes back to the deck"
            )
            assert.are.equal(0, count_in(physical_names(), "S39B Greatblade"), "and its card comes back out of the box")
            assert.are.same(multiset(State.players.player1.deck), multiset(physical_names()))
            -- 🔴 REVIEW-ROUND FINDING: this abort arm's own `settle()` could be
            -- DELETED with the whole suite green. The card printed "Shuffle your
            -- deck"; an abort still owes it, and only a shuffle count can see
            -- that (every membership assertion is permutation-blind).
            assert.are.equal(1, shuffles, "the abort still shuffles -- the card says so")
        end)

        it("refuses the swap, without stranding anything, when the bearer's item is UNBOUND", function()
            -- ⚠️ A REAL AND DELIBERATE NARROWING, STATED RATHER THAN HIDDEN. An
            -- item put on a unit by a TWO-ARG equip has no card to move, and
            -- proceeding would recreate the exact divergence CA-41 closes. The
            -- ordinary in-game equip binds (phases.lua's drop handler passes the
            -- guid), so what reaches this arm is a legacy save or one of the
            -- three unbound-equip sites the audit records as out of scope.
            seed({ "Alpha", "S39B Blade", "Charlie", "Delta" })
            local ally = make_unit({ unit_id = "s39b_ally_unbound", owner = "player1" })
            EffectRegistry.equip_attachment(ally, "S39B Greatblade") -- two-arg: unbound
            local lines = capture_prints()

            cast_barter("s39b_caster_unbound", { "S39B Blade", ally .. "|S39B Greatblade", ally })

            assert.are.same({ "S39B Greatblade" }, State.units[ally].attachments, "the bearer keeps its own item")
            assert.are.equal(
                0,
                count_in(State.players.player1.deck, "S39B Greatblade"),
                "and it is NOT in the deck as well -- that duplication is the defect"
            )
            assert.are.same(multiset(State.players.player1.deck), multiset(physical_names()))
            assert.is_true(
                any_line_matches(lines, "S39B Greatblade"),
                "and the caster is told which card blocked it: " .. table.concat(lines, " | ")
            )
        end)

        it("still works headlessly, exactly as it did before S39", function()
            -- Every spec written before a physical fixture existed runs here,
            -- and so does a Deck-Importer game before unpack. Refusing would
            -- turn Barter into a no-op that still charges its echo.
            install_no_deck({ "Alpha", "S39B Blade", "Charlie" })
            _G.CARD_DB["S39B Blade"] =
                { card_type = "attachment", name = "S39B Blade", rank = "basic", echo_cost = 1, skills = {} }
            _G.CARD_DB["S39B Greatblade"] =
                { card_type = "attachment", name = "S39B Greatblade", rank = "elite", echo_cost = 2, skills = {} }
            local ally = make_unit({ unit_id = "s39b_ally_head", owner = "player1" })
            EffectRegistry.equip_attachment(ally, "S39B Greatblade")

            cast_barter("s39b_caster_head", { "S39B Blade", ally .. "|S39B Greatblade", ally })

            assert.are.same({ "S39B Blade" }, State.units[ally].attachments, "the swap happens logically")
            assert.are.equal(1, count_in(State.players.player1.deck, "S39B Greatblade"))
            assert.are.equal(0, count_in(State.players.player1.deck, "S39B Blade"))
        end)
    end)

    describe("S38: Call to Arms' no-item branch", function()
        it("SKIPS the shuffle when the engine's deck and the deck box disagree", function()
            -- The seat-reachable instance of the identical hazard. S37 converted
            -- this branch to a bare Bridge.shuffle_deck; its equip branch leaves
            -- the engine's list one entry SHORTER than the box (the pinned CA-41
            -- residual above), so a Call to Arms that finds nothing, cast after
            -- one that equipped, re-mints the docked item into the engine's deck.
            --
            -- 🔴 THE SPY IS NOT DECORATION HERE, IT IS THE ONLY DETERMINISTIC
            -- DETECTOR. Measured by an independent verifier: with this branch
            -- reverted to a bare `Phases._shuffle_deck`, the other two
            -- assertions cannot see it -- `count_in` is multiset-preserving and
            -- `shuffles` counts PHYSICAL shuffles only -- leaving the
            -- exact-list comparison as the sole discriminator. On a 4-card deck
            -- Fisher-Yates returns the identity permutation 1 time in 24, so the
            -- test went GREEN on 1 of 21 `--shuffle` runs. Plain `busted` hid it
            -- completely: a fixed test order fixes the RNG stream. A spy counts
            -- calls, and calls do not have a 1-in-24 chance of not happening.
            _G.CARD_DB["S37 Filler"] = { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} }
            install_deck({ "S37 Filler", "Alpha", "Bravo" })
            table.insert(State.players.player1.deck, "S38 Ghost")
            local expected = copy_list(State.players.player1.deck)
            local logical_shuffles = spy_logical_shuffle()
            local uid = make_unit({ unit_id = "s38_cta_caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Call to Arms", 10)

            Spells.play_spell("player1", "Call to Arms", { "hand" })

            assert.are.equal(
                0,
                logical_shuffles(),
                "a bare Phases._shuffle_deck here is CA-44 again, and it is the only thing about this "
                    .. "branch that a permutation-blind assertion cannot miss"
            )
            assert.are.equal(1, count_in(State.players.player1.deck, "S38 Ghost"))
            assert.are.same(expected, State.players.player1.deck)
            assert.are.equal(0, shuffles)
        end)
    end)

    describe('S38: the source-scan fence on _resolvers["barter"]', function()
        ---Read the barter resolver's body out of lua/effects/spells.lua -- the
        ---mechanism s33_mutation_fixes_spec.lua established for lua/phases.lua
        ---and s35_micro_guards_spec.lua reuses for this file.
        ---
        ---🔴 ANCHORED ON THE ASSIGNMENT, NOT THE KEY, AND THE FLOOR TEST BELOW
        ---IS WHY. `s35_micro_guards_spec.lua`'s version searches for
        ---`_resolvers["<effect>"]` alone; for `barter` the FIRST match in the
        ---file is a prose mention 3,600 lines earlier, inside the card's own def
        ---comment, so the slice was an 800-character comment sandwich and every
        ---count below read zero while the assertions still "passed" in the sense
        ---of finding nothing wrong. Both anchors are therefore line-anchored
        ---assignments, which no comment in this file spells.
        ---@return string
        local function barter_block()
            local fh = io.open("lua/effects/spells.lua", "r")
            assert.is_not_nil(fh, "could not read lua/effects/spells.lua")
            local src = fh:read("*a")
            fh:close()
            local open = src:find('\n_resolvers["barter"] = function', 1, true)
            assert.is_not_nil(open, "no resolver named barter")
            local close = src:find('\n_resolvers["', open + 1, true)
            assert.is_not_nil(close, "barter is the last resolver -- the scan needs a new end anchor")
            return src:sub(open, close - 1)
        end

        local function count_plain(haystack, needle)
            local n, idx = 0, 1
            while true do
                local s, e = haystack:find(needle, idx, true)
                if not s then
                    return n
                end
                n = n + 1
                idx = e + 1
            end
        end

        it("reads a barter body that is really there -- the anti-vacuity floor", function()
            local block = barter_block()
            assert.is_true(#block > 3000, "an empty or truncated slice makes every count below trivially satisfiable")
            assert.is_true(
                count_plain(block, "_barter_ally_can_take(ally_id, holder_id)") >= 1,
                "it is barter's own body"
            )
            -- S43 / CA-50 respelt this needle: the tutored equip is FOUR-ARG now
            -- (`nil` guid, `{ reason = "play" }`), because the registry's one
            -- on_item_equipped emitter fires for every non-relic equip in the
            -- tree and only the reason distinguishes a PLAY from a rollback or a
            -- transfer. Matched literally, not by pattern -- a floor that would
            -- accept `equip_attachment(ally_id, item_name` with any tail could
            -- not tell the play site from the rollback site.
            local play_equip = 'EffectRegistry.equip_attachment(ally_id, item_name, nil, { reason = "play" })'
            assert.is_true(
                count_plain(block, play_equip) >= 1,
                "and it reaches all the way to the terminal, so the ONE bare shuffle counted below is that one"
            )
        end)

        it("routes SEVEN shuffles through the guard -- six refusal arms and the terminal", function()
            -- S39: the terminal, which S38 had to leave bare. It is ONE textual
            -- site rather than four because every way out of the resolver
            -- funnels through the latched `settle()` -- the success path from
            -- inside the take's completion, the three abort paths inline after
            -- their rollback.
            --
            -- S56 / CA-38 (G24) added the SIXTH refusal arm: a named item whose
            -- every printed skill has no engine code is refused post-charge,
            -- with a line, before the ally is even looked up. Nothing has left
            -- the deck on that path either, so it shuffles through the same
            -- guard as the five before it.
            -- S130 (Barter by card text + FAQ p16) added THREE arms that leave
            -- the deck untouched and shuffle through the guard: no item returned
            -- (the FAQ's reshuffle), a return that is not allowed, and a return
            -- that did not happen.
            assert.are.equal(
                10,
                count_plain(barter_block(), "Phases.shuffle_deck_if_synced("),
                "each shuffle happens against a deck box it has verified it still agrees with"
            )
        end)

        it("leaves NO bare Phases._shuffle_deck -- the CA-41 terminal is closed", function()
            -- ⚠️ THIS COUNT WAS 1 UNTIL S39, AND THE 1 WAS DELIBERATE. The
            -- terminal sat downstream of the two CA-41 sites, which pushed the
            -- decks apart in opposite directions at EQUAL TOTALS -- so a resync
            -- there deleted the swapped-out item and duplicated the tutored one.
            -- Both sites now move the real cards, so the guard has something
            -- true to check and the bare Fisher-Yates is gone from THIS RESOLVER.
            -- (Not from the engine: this fence only ever reads the barter block.)
            assert.are.equal(
                0,
                count_plain(barter_block(), "Phases._shuffle_deck("),
                "a logical-only shuffle permutes the engine's list while the deck box keeps its own "
                    .. "order -- the peeks read position and the next resync rebuilds the engine list from the box"
            )
        end)

        it("gives each arm its OWN beacon tag, so the silent arms stay tellable apart", function()
            local block = barter_block()
            for _, tag in ipairs({
                "not in your deck",
                "not an item",
                -- S56 / CA-38: the dead-item arm.
                "the named item is not implemented",
                "no such ally",
                "not yours",
                "cannot take",
                -- S130: the three return arms.
                "no item returned",
                "the return is not allowed",
                "the return did not happen",
                -- S39's terminal. Named too, because a chat log that says a
                -- shuffle was skipped is useless if it cannot say WHICH.
                "the swap is resolved",
            }) do
                assert.are.equal(1, count_plain(block, tag), "exactly one arm may claim the tag '" .. tag .. "'")
            end
        end)

        it(
            "moves BOTH cards -- the two mirrors are present, and the rollback re-equip carries GUID + reason",
            function()
                -- 🔴 THE ANTI-VACUITY FLOOR FOR CA-41 ITSELF. Every count above is a
                -- statement about shuffles; none of them would notice the two mirror
                -- calls being deleted, which is the whole of this change.
                local block = barter_block()
                assert.is_true(
                    count_plain(block, "Phases.mirror_deck_unequip(") >= 1,
                    "the swapped-out card goes back to the deck box"
                )
                assert.is_true(
                    count_plain(block, "Phases.mirror_deck_equip(") >= 1,
                    "and the tutored card comes out of it"
                )
                -- TWO claims in one literal, and both are load-bearing:
                --  * `returned_guid` (S27 B1) -- a re-equip without it leaves a
                --    previously bound item unbound for the rest of the game;
                --  * `{ reason = "rollback" }` (S43 / CA-50) -- this arm restores an
                --    item a refused swap had already taken off, so it is NOT a play.
                --    Without the reason it defaults to "play" and Hammerhaft's
                --    Heritage offers its draw on a swap that did not happen.
                -- Matched literally: the play site three hundred lines below is the
                -- SAME function with a different tail, so a loosened needle would
                -- accept either one for the other.
                assert.is_true(
                    count_plain(
                        block,
                        'EffectRegistry.equip_attachment(holder_id, returned, returned_guid, { reason = "rollback" })'
                    ) >= 1,
                    "the rollback re-equip must carry BOTH the bound GUID and the rollback reason"
                )
            end
        )
    end)
    -- =========================================================
    -- S40 / CA-46: every "draw a card" EFFECT moves the real card.
    --
    -- `Bridge.draw_card` has always been the mirrored primitive -- logical pop
    -- plus a physical `takeObject{ top = true }` -- but only the round refresh
    -- and the mulligan ever used it. Seven printed draw EFFECTS (Hammerhaft's
    -- Heritage, Trial of Stone's three arms, Chaotic Bargain's two rolls and
    -- Death's Call) called `Phases._draw_card` directly, which pops the
    -- engine's list and touches nothing on the table. After any one of them
    -- the engine's deck is one card SHORTER than the deck box with the SAME
    -- card still a face in it. Before S40 `Bridge.draw_card` coupled the two by
    -- ORDER, so every later draw dealt a different card than the engine
    -- recorded; it takes by NAME now, and the residual is the count divergence
    -- itself -- the guarded terminal refuses, and an unguarded resync re-mints.
    -- Found by S39's review round because CA-41's guarded terminal is
    -- the first thing that NOTICES: with Hammerhaft's Heritage, every Barter
    -- ended in a refused shuffle blaming Barter for someone else's divergence.
    --
    -- The fix is one public wrapper, `Phases.draw_card`, that resolvers call
    -- instead -- the deck-mirror layering S38 established (resolvers call
    -- Phases.* for deck moves; they do call Bridge.* for geometry and attachment
    -- card moves). Its no-Bridge arm is `Phases._draw_card` itself, so every
    -- pre-fixture spec sees exactly what it saw before.
    --
    -- 🔴 THE FIXTURE NEEDS A HAND ZONE AT OR ABOVE THE DECK'S Y. `Bridge.
    -- draw_card` takes to the hand zone's position, `tts_mock`'s default object
    -- sits at (0, 0, 0), and the fixture's merge gate is `pos.y < deck_y` (with
    -- |x|, |z| < 1 as a second condition) -- so without `install_hand_zones`
    -- every drawn card bounced straight back into the box at the bottom and the
    -- engine believed it had left. The zones below sit at y = deck_y, which is
    -- the operative property; their x/z distance is belt-and-braces. The first
    -- two honesty tests below are that exact trap.
    -- =========================================================
    describe("S40 CA-46: every draw EFFECT moves the real card", function()
        ---A hand zone per seat AT the deck's y (the fixture merges only strictly
        ---below it), placed far in x/z as belt-and-braces, registered in `world`
        ---so Bridge.draw_card's hand-zone lookup finds a zone whose position
        ---does not merge the taken card back into the box. Must run AFTER
        ---install_deck, which resets `world`.
        local function install_hand_zones()
            for pk, guid in pairs({ player1 = Config.GUIDS.red_hand_zone, player2 = Config.GUIDS.blue_hand_zone }) do
                world[guid] = _tts_mock.make_object({
                    guid = guid,
                    getPosition = function()
                        return { x = (pk == "player1") and -20 or 20, y = deck_y, z = -30 }
                    end,
                })
            end
        end

        local function seed_deck(names)
            install_deck(names)
            install_hand_zones()
        end

        local function seed_items()
            _G.CARD_DB["S40 Blade"] =
                { card_type = "attachment", name = "S40 Blade", rank = "basic", echo_cost = 1, skills = {} }
        end

        ---Answer Hammerhaft's Heritage's S43 "may draw?" prompt with YES, INLINE.
        ---
        ---🔴 THE TIMING IS THE POINT OF THIS WHOLE BLOCK, so the prompt cannot
        ---simply be resolved after the cast returns. CA-46 is about the draw
        ---landing BETWEEN a tutor's `_remove_from_deck` and its
        ---`mirror_deck_equip` -- the window in which the engine's `deck[1]` is
        ---NOT the deck box's top row. A draw deferred to after the terminal
        ---would sit outside that window and every assertion below would pass for
        ---the wrong reason.
        ---
        ---`State._decision_auto_resolver` is exactly that: `enqueue_decision`
        ---bypasses the queue and answers synchronously, from inside
        ---`EffectRegistry.equip_attachment`, which is where the pre-S43 draw
        ---happened. Nothing else in these casts raises a decision -- they go
        ---through the SCRIPTED door with their answers already composed -- so
        ---the `nil` fallback is never reached.
        local function answer_draw_yes()
            State._decision_auto_resolver = function(d)
                if d and d.type == "hammerhafts_heritage_draw" then
                    return { draw = true }
                end
                return nil
            end
            finally(function()
                State._decision_auto_resolver = nil
            end)
        end

        ---Count calls to one function on a module or object for one test.
        local function spy_calls(holder, fname)
            local n = 0
            local real = holder[fname]
            holder[fname] = function(...)
                n = n + 1
                return real(...)
            end
            finally(function()
                holder[fname] = real
            end)
            return function()
                return n
            end
        end

        local function accepted(res, what)
            assert.is_true(
                res ~= nil and res.valid == true,
                "PRECONDITION (" .. what .. "): the cast was ACCEPTED, refused with: " .. tostring(res and res.reason)
            )
        end

        -- =========================================================
        -- Honesty floor for this block.
        -- =========================================================

        it("a `top = true` take lands on the table when aimed at the hand zone -- the anti-vacuity floor", function()
            seed_deck({ "Alpha", "Bravo", "Charlie" })
            local hz = getObjectFromGUID(Config.GUIDS.red_hand_zone)
            local card = deck.takeObject({ top = true, position = hz.getPosition() })
            assert.is_not_nil(card)
            assert.are.equal("dkc001", card.getGUID(), "the TOP row, not a name match")
            assert.are.same({ "Bravo", "Charlie" }, physical_names(), "and it did not merge back in at the bottom")
            assert.are.equal(card, getObjectFromGUID("dkc001"), "the spawned card is resolvable by GUID")
        end)

        it(
            "the same take aimed at the ORIGIN merges back -- so a missing hand zone would hide every bug here",
            function()
                install_deck({ "Alpha", "Bravo", "Charlie" })
                deck.takeObject({ top = true, position = { x = 0, y = 0, z = 0 } })
                assert.are.same({ "Bravo", "Charlie", "Alpha" }, physical_names())
            end
        )

        -- =========================================================
        -- The primitive and the wrapper.
        -- =========================================================

        it("Phases._draw_card reports the card it drew, and nil when it drew nothing", function()
            install_no_deck({ "Alpha" })
            assert.are.equal("Alpha", Phases._draw_card("player1"))
            assert.is_nil(Phases._draw_card("player1"), "an empty deck draws nothing, and says so")
        end)

        it("Phases.draw_card moves the real top card and leaves the two decks in agreement", function()
            seed_deck({ "Alpha", "Bravo", "Charlie" })

            local drawn = Phases.draw_card("player1")

            assert.are.equal("Alpha", drawn)
            assert.are.same({ "Alpha" }, State.players.player1.hand)
            assert.are.same({ "Bravo", "Charlie" }, State.players.player1.deck)
            assert.are.same(
                State.players.player1.deck,
                physical_names(),
                "ELEMENT-WISE here because nothing in this test reorders the box; the primitive itself "
                    .. "guarantees the MULTISET (see the review-round tests below)"
            )
            assert.is_not_nil(world["dkc001"], "the drawn card is a real object on the table now")
        end)

        it("Phases.draw_card with Bridge loaded but no deck object does the logical half alone", function()
            -- NOT the headless arm: install_no_deck nils Bridge._resolve_deck,
            -- not Bridge, so this goes through Bridge.draw_card with a nil deck.
            install_no_deck({ "Alpha", "Bravo" })
            local drawn = Phases.draw_card("player1")
            assert.are.equal("Alpha", drawn)
            assert.are.same({ "Alpha" }, State.players.player1.hand)
            assert.are.same({ "Bravo" }, State.players.player1.deck)
        end)

        it("Phases.draw_card with NO Bridge at all is exactly the logical draw -- the true headless arm", function()
            install_no_deck({ "Alpha", "Bravo" })
            local saved_bridge = _G.Bridge
            _G.Bridge = nil
            finally(function()
                _G.Bridge = saved_bridge
            end)
            local drawn = Phases.draw_card("player1")
            assert.are.equal("Alpha", drawn)
            assert.are.same({ "Alpha" }, State.players.player1.hand)
            assert.are.same({ "Bravo" }, State.players.player1.deck)
        end)

        it("Phases.draw_card takes NO physical card when the engine deck is already empty", function()
            -- The deck box still holds a card here -- a divergence someone else
            -- made. A draw that pops nothing logically must not deal a card the
            -- engine will never record: that is CA-46 with the sign flipped.
            seed_deck({ "Alpha" })
            State.players.player1.deck = {}
            local takes = spy_calls(deck, "takeObject")

            Phases.draw_card("player1")

            assert.are.equal(0, takes(), "nothing popped logically, so nothing is taken physically")
            assert.is_true(State.players.player1.deck_empty_loss, "and the empty-deck loss still registers")
            assert.are.same({ "Alpha" }, physical_names())
        end)

        -- =========================================================
        -- The eight call sites (seven printed effect arms), by behaviour. The
        -- fence at the bottom of this file pins the SOURCE; these pin that each
        -- printed effect really reaches the table. Trial of Stone's two other
        -- arms -- defender gone, defender wins -- are in the review-round block
        -- further down, with the orderings that first draft never varied.
        -- =========================================================

        it("Hammerhaft's Heritage: the on_item_equipped draw is physical", function()
            seed_items()
            seed_deck({ "Alpha", "Bravo", "Charlie" })
            Legacies.register("player1", "Hammerhaft's Heritage")
            answer_draw_yes()
            local ally = make_unit({ unit_id = "s40_hh_ally", owner = "player1" })

            assert.is_true(EffectRegistry.equip_attachment(ally, "S40 Blade"), "PRECONDITION: the equip fires")

            assert.are.same({ "Alpha" }, State.players.player1.hand, "PRECONDITION: the legacy drew")
            assert.are.same(State.players.player1.deck, physical_names(), "and the deck box lost the same card")
        end)

        it("Hammerhaft's Heritage + Barter: the terminal shuffle RUNS instead of refusing", function()
            -- 🔴 THE INTERACTION CA-46 WAS FOUND BY. `EffectRegistry.equip_-
            -- attachment` fires on_item_equipped BETWEEN Barter's
            -- `_remove_from_deck` and its `mirror_deck_equip`, so a logical-only
            -- draw there left the decks one apart by the time the guarded
            -- terminal compared them -- and `shuffle_deck_if_synced` refused,
            -- naming Barter as the culprit, on EVERY equip for that seat.
            seed_items()
            seed_deck({ "Alpha", "S40 Blade", "Charlie", "Delta" })
            Legacies.register("player1", "Hammerhaft's Heritage")
            answer_draw_yes()
            local lines = capture_prints()
            local logical_shuffles = spy_logical_shuffle()
            local ally = make_unit({ unit_id = "s40_hhb_ally", owner = "player1" })
            local caster = make_unit({ unit_id = "s40_hhb_caster", owner = "player1" })
            -- S130: Barter equips only "If you do" return "an item you own in
            -- play" (card text); the caster returns its own bound S40 Old.
            _G.CARD_DB["S40 Old"] =
                { card_type = "attachment", name = "S40 Old", rank = "basic", echo_cost = 1, skills = {} }
            table_card("old_card_hhb", "S40 Old")
            assert.is_true(
                EffectRegistry.equip_attachment(caster, "S40 Old", "old_card_hhb", { reason = "transfer" }),
                "PRECONDITION"
            )
            activate_unit(caster)
            give_spell("player1", "Barter", 10)

            local res = Spells.play_spell("player1", "Barter", { "S40 Blade", caster .. "|S40 Old", ally })

            accepted(res, "Barter")
            assert.are.same({ "S40 Blade" }, State.units[ally].attachments, "PRECONDITION: the equip happened")
            assert.are.equal(1, count_in(State.players.player1.hand, "Alpha"), "the legacy's draw landed in hand")
            assert.are.same(
                multiset(State.players.player1.deck),
                multiset(physical_names()),
                "the two decks agree -- both lost the tutored card AND the drawn one"
            )
            assert.are.equal(1, shuffles, "so the terminal shuffle RAN")
            assert.are.equal(0, logical_shuffles())
            assert.is_false(
                any_line_matches(lines, "do not agree"),
                "and nobody is blamed: this line fired on every equip for a Hammerhaft seat before S40"
            )
        end)

        it("Chaotic Bargain's EVEN roll draws two real cards", function()
            seed_deck({ "Alpha", "Bravo", "Charlie", "Delta" })
            local caster = make_unit({ unit_id = "s40_cb_caster", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", "Chaotic Bargain", 10)

            local res = Spells.play_spell("player1", "Chaotic Bargain", { 4 })

            accepted(res, "Chaotic Bargain even")
            assert.are.equal(1, count_in(State.players.player1.hand, "Alpha"))
            assert.are.equal(1, count_in(State.players.player1.hand, "Bravo"))
            assert.are.same({ "Charlie", "Delta" }, physical_names(), "two real cards left the box, top first")
            assert.are.same(State.players.player1.deck, physical_names())
        end)

        it("Chaotic Bargain's ODD roll discards, then draws one real card", function()
            seed_deck({ "Alpha", "Bravo", "Charlie" })
            local caster = make_unit({ unit_id = "s40_cbo_caster", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", "Chaotic Bargain", 10)
            table.insert(State.players.player1.hand, "Filler")

            local res = Spells.play_spell("player1", "Chaotic Bargain", { 3, "Filler" })

            accepted(res, "Chaotic Bargain odd")
            assert.are.equal(1, count_in(State.players.player1.discard, "Filler"), "PRECONDITION: the discard happened")
            assert.are.equal(1, count_in(State.players.player1.hand, "Alpha"))
            assert.are.same({ "Bravo", "Charlie" }, physical_names())
            assert.are.same(State.players.player1.deck, physical_names())
        end)

        it("Trial of Stone: the winner's draw is physical", function()
            seed_deck({ "Alpha", "Bravo" })
            Combat._die_override = 18
            Combat._die_override_persist = true
            finally(function()
                Combat._die_override = nil
                Combat._die_override_persist = false
            end)
            local caster = make_unit({ unit_id = "s40_tos_caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "s40_tos_ally",
                owner = "player1",
                max_health = 30,
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "6/3", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            local defender = make_unit({
                unit_id = "s40_tos_def",
                owner = "player2",
                max_health = 30,
                position = { 3.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            activate_unit(caster)
            give_spell("player1", "Trial of Stone", 10)

            local res = Spells.play_spell("player1", "Trial of Stone", { ally, defender })

            accepted(res, "Trial of Stone")
            assert.are.equal(1, count_in(State.players.player1.hand, "Alpha"), "PRECONDITION: the ally won and drew")
            assert.are.same({ "Bravo" }, physical_names(), "and the deck box lost the same card")
        end)

        it("Death's Call: the per-defeat draw is physical", function()
            _G.CARD_DB["S40 Neutral"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                faction = "Primal Blood",
                stats = {
                    accuracy = 2,
                    defense = 12,
                    health = 5,
                    power_graze = 1,
                    power_hit = 3,
                    range = 0,
                    speed = 6,
                },
                subtypes = { "Human" },
                skills = {},
            }
            seed_deck({ "Alpha", "Bravo" })
            local caster = make_unit({ unit_id = "s40_dc_caster", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", "Death's Call", 10)
            local victim = make_unit({
                unit_id = "s40_dc_victim",
                owner = "player2",
                card_name = "S40 Neutral",
                health = 2,
                max_health = 5,
            })

            local res = Spells.play_spell("player1", "Death's Call", {})

            accepted(res, "Death's Call")
            assert.is_nil(State.units[victim], "PRECONDITION: the victim fell")
            assert.are.equal(1, count_in(State.players.player1.hand, "Alpha"), "PRECONDITION: the caster drew for it")
            assert.are.same({ "Bravo" }, physical_names(), "and the deck box lost the same card")
        end)

        -- =========================================================
        -- 🔴 THE REVIEW ROUND'S BLOCKER, PINNED. Every test above seeds a deck
        -- in which the engine's top and the box's top coincide, and that is the
        -- one thing the mirrored draw was sensitive to. Hammerhaft's Heritage
        -- draws from INSIDE `EffectRegistry.equip_attachment`, which Barter
        -- calls after `_remove_from_deck` and before `mirror_deck_equip`, and
        -- Call to Arms calls after its reveal loop has popped N cards off the
        -- engine's list and before it puts them back -- so in both windows the
        -- engine's `deck[1]` is NOT the box's top row. The first S40 draft's
        -- `takeObject{ top = true }` dealt the wrong real card in every one of
        -- these. The take is by NAME now; each test below asserts which real
        -- card left the box, not merely that one did.
        -- =========================================================

        it(
            "Barter + Hammerhaft with the tutored item ON TOP of the deck still swaps, and draws the right card",
            function()
                -- Engine after _remove_from_deck: [Alpha, Charlie, Delta]; box still
                -- [Blade, Alpha, Charlie, Delta]. The draw pops Alpha. A top-take
                -- would lift the Blade, the mirror would then not find it, and the
                -- whole swap aborted with the item's own card sitting in the hand.
                seed_items()
                seed_deck({ "S40 Blade", "Alpha", "Charlie", "Delta" })
                Legacies.register("player1", "Hammerhaft's Heritage")
                answer_draw_yes()
                local lines = capture_prints()
                local ally = make_unit({ unit_id = "s40_top_ally", owner = "player1" })
                local caster = make_unit({ unit_id = "s40_top_caster", owner = "player1" })
                -- S130: Barter equips only "If you do" return "an item you own in
                -- play" (card text); the caster returns its own bound S40 Old.
                _G.CARD_DB["S40 Old"] =
                    { card_type = "attachment", name = "S40 Old", rank = "basic", echo_cost = 1, skills = {} }
                table_card("old_card_top", "S40 Old")
                assert.is_true(
                    EffectRegistry.equip_attachment(caster, "S40 Old", "old_card_top", { reason = "transfer" }),
                    "PRECONDITION"
                )
                activate_unit(caster)
                give_spell("player1", "Barter", 10)

                accepted(
                    Spells.play_spell("player1", "Barter", { "S40 Blade", caster .. "|S40 Old", ally }),
                    "Barter, item on top"
                )

                assert.are.same(
                    { "S40 Blade" },
                    State.units[ally].attachments,
                    "the swap went through: " .. table.concat(lines, " | ")
                )
                assert.are.equal(1, count_in(State.players.player1.hand, "Alpha"), "the legacy drew Alpha")
                assert.is_not_nil(world["dkc002"], "and the REAL Alpha card (row 2) is what left the box")
                assert.are.equal(
                    0,
                    count_in(physical_names(), "S40 Blade"),
                    "the Blade's card is on the dock, not in the hand"
                )
                assert.are.same(multiset(State.players.player1.deck), multiset(physical_names()))
                assert.are.equal(1, shuffles, "the terminal shuffle ran")
                assert.is_false(any_line_matches(lines, "the swap is off"))
                assert.is_false(any_line_matches(lines, "do not agree"))
            end
        )

        it(
            "Call to Arms + Hammerhaft: the draw takes the card the engine popped, not the first REVEALED one",
            function()
                -- Reveal loop pops Alpha, Bravo (non-items) and the Blade off the
                -- engine's list; the equip fires the draw while the box still
                -- holds all five. Engine deck[1] is Charlie; the box's top is Alpha.
                seed_items()
                seed_deck({ "Alpha", "Bravo", "S40 Blade", "Charlie", "Delta" })
                Legacies.register("player1", "Hammerhaft's Heritage")
                answer_draw_yes()
                local lines = capture_prints()
                local ally = make_unit({ unit_id = "s40_cta_ally", owner = "player1" })
                local caster = make_unit({ unit_id = "s40_cta_caster", owner = "player1" })
                activate_unit(caster)
                give_spell("player1", "Call to Arms", 10)

                accepted(Spells.play_spell("player1", "Call to Arms", { "play", ally }), "Call to Arms")

                assert.are.same({ "S40 Blade" }, State.units[ally].attachments, "PRECONDITION: the item was equipped")
                assert.are.equal(1, count_in(State.players.player1.hand, "Charlie"), "the engine drew Charlie")
                assert.is_not_nil(world["dkc004"], "and the REAL Charlie card (row 4) is what left the box")
                assert.is_nil(world["dkc001"], "Alpha, the box's top, never left it")
                assert.are.equal(0, count_in(State.players.player1.hand, "Alpha"))
                assert.are.same(
                    multiset(State.players.player1.deck),
                    multiset(physical_names()),
                    "revealed cards back at the bottom, Blade on the dock, Charlie in hand: the two decks agree"
                )
                assert.are.equal(1, shuffles, "so Call to Arms' terminal shuffle ran")
                assert.is_false(any_line_matches(lines, "do not agree"))
            end
        )

        it("Barter's SWAP branch + Hammerhaft: the returned item is not dealt straight back into the hand", function()
            -- The bearer's own item goes back into the box at the TOP (putObject
            -- staged above), while the engine appends it at the BOTTOM. A
            -- top-take inside the equip then handed the player the very item
            -- they had just traded away.
            seed_items()
            _G.CARD_DB["S40 Old"] =
                { card_type = "attachment", name = "S40 Old", rank = "basic", echo_cost = 1, skills = {} }
            seed_deck({ "Alpha", "S40 Blade", "Charlie" })
            Legacies.register("player1", "Hammerhaft's Heritage")
            answer_draw_yes()
            local lines = capture_prints()
            local ally = make_unit({ unit_id = "s40_swap_ally", owner = "player1" })
            table_card("old_card", "S40 Old")
            assert.is_true(
                EffectRegistry.equip_attachment(ally, "S40 Old", "old_card"),
                "PRECONDITION: bearer wears it"
            )
            local caster = make_unit({ unit_id = "s40_swap_caster", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", "Barter", 10)

            -- S130: the return is named (Barter card text "You may return").
            accepted(Spells.play_spell("player1", "Barter", { "S40 Blade", ally .. "|S40 Old", ally }), "Barter swap")

            assert.are.same({ "S40 Blade" }, State.units[ally].attachments, "PRECONDITION: the swap happened")
            assert.are.equal(1, count_in(State.players.player1.hand, "Alpha"), "the legacy drew Alpha")
            assert.are.equal(0, count_in(State.players.player1.hand, "S40 Old"), "and NOT the item just returned")
            assert.are.equal(1, count_in(physical_names(), "S40 Old"), "which is still in the box")
            assert.are.same(multiset(State.players.player1.deck), multiset(physical_names()))
            assert.are.equal(1, shuffles)
            assert.is_false(any_line_matches(lines, "do not agree"))
        end)

        it("Trial of Stone: the DEFENDER's owner draws from their own deck box", function()
            -- The one site that draws for the OTHER seat. `install_deck` maps
            -- only player1, so every earlier test ran this arm headless.
            seed_deck({ "Alpha" })
            local deck2 = physical_deck({ "Xray", "Yankee" })
            -- physical_deck numbers its rows dkc001.. for every deck; give
            -- player2's rows their own GUIDs so the shared world registry
            -- cannot confuse the two boxes.
            for i, row in ipairs(deck2.getData().ContainedObjects) do
                row.GUID = string.format("p2c%03d", i)
            end
            State.players.player2.deck = { "Xray", "Yankee" }
            Bridge._resolve_deck = function(pk)
                if pk == "player1" then
                    return deck
                elseif pk == "player2" then
                    return deck2
                end
                return nil
            end
            install_hand_zones()
            Combat._die_override = 18
            Combat._die_override_persist = true
            finally(function()
                Combat._die_override = nil
                Combat._die_override_persist = false
            end)
            local caster = make_unit({ unit_id = "s40_tos2_caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "s40_tos2_ally",
                owner = "player1",
                max_health = 30,
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            local defender = make_unit({
                unit_id = "s40_tos2_def",
                owner = "player2",
                max_health = 30,
                position = { 3.5, 1, 0 },
                stats = { acc = 5, pow = "8/4", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            activate_unit(caster)
            give_spell("player1", "Trial of Stone", 10)

            accepted(Spells.play_spell("player1", "Trial of Stone", { ally, defender }), "Trial of Stone")

            assert.are.equal(1, count_in(State.players.player2.hand, "Xray"), "PRECONDITION: the defender won and drew")
            local names2 = {}
            for _, c in ipairs(deck2.getData().ContainedObjects) do
                table.insert(names2, c.Nickname)
            end
            assert.are.same({ "Yankee" }, names2, "and player2's deck box lost the same card")
            assert.are.same({ "Alpha" }, physical_names(), "player1's box was not touched")
        end)

        it("Death's Call: two defeats take two real cards, the second from a box that already lost its top", function()
            _G.CARD_DB["S40 Neutral"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                faction = "Primal Blood",
                stats = {
                    accuracy = 2,
                    defense = 12,
                    health = 5,
                    power_graze = 1,
                    power_hit = 3,
                    range = 0,
                    speed = 6,
                },
                subtypes = { "Human" },
                skills = {},
            }
            seed_deck({ "Alpha", "Bravo", "Charlie" })
            local caster = make_unit({ unit_id = "s40_dc2_caster", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", "Death's Call", 10)
            local v1 = make_unit({
                unit_id = "s40_dc2_v1",
                owner = "player2",
                card_name = "S40 Neutral",
                health = 2,
                max_health = 5,
            })
            local v2 = make_unit({
                unit_id = "s40_dc2_v2",
                owner = "player2",
                card_name = "S40 Neutral",
                health = 2,
                max_health = 5,
            })

            accepted(Spells.play_spell("player1", "Death's Call", {}), "Death's Call x2")

            assert.is_nil(State.units[v1])
            assert.is_nil(State.units[v2])
            assert.are.equal(1, count_in(State.players.player1.hand, "Alpha"))
            assert.are.equal(1, count_in(State.players.player1.hand, "Bravo"))
            assert.are.same({ "Charlie" }, physical_names(), "both real cards left the box")
            assert.are.same(State.players.player1.deck, physical_names())
        end)

        -- S126: AMENDED BY THE JULY 2026 FAQ p24, TRIAL OF STONE: "do I count the
        -- damage before or after it is reduced and/or prevented? A: After the
        -- damage is reduced/prevented." The comparison now counts damage DEALT;
        -- a defender gone before the ally's damage landed was dealt 0, so the
        -- 0-0 tie draws for nobody ("If both units dealt the same amount ...
        -- which player draws a card? A: None of them.").
        it("Trial of Stone: the DEFENDER-GONE arm is a 0-0 tie -- nobody draws", function()
            -- The resolver's first arm: the defender is already gone when the
            -- ally's roll comes back. A physical die roll is asynchronous and
            -- a reaction in that window can defeat the defender; under the
            -- override the roll is synchronous and nothing can intervene, so
            -- the review round measured that no test had ever entered this
            -- arm. The roll is DEFERRED here and the defender removed between.
            seed_deck({ "Alpha", "Bravo" })
            local real_roll = Combat.roll_die
            local parked
            Combat.roll_die = function(_owner, cb)
                parked = cb
            end
            finally(function()
                Combat.roll_die = real_roll
            end)
            local caster = make_unit({ unit_id = "s40_tosg_caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "s40_tosg_ally",
                owner = "player1",
                max_health = 30,
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "6/3", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            local defender = make_unit({
                unit_id = "s40_tosg_def",
                owner = "player2",
                max_health = 30,
                position = { 3.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            activate_unit(caster)
            give_spell("player1", "Trial of Stone", 10)

            -- An async resolver parked at its roll reports nothing yet; only a
            -- REFUSAL carries valid = false, and that is what this guards.
            local res = Spells.play_spell("player1", "Trial of Stone", { ally, defender })
            assert.is_false(
                res ~= nil and res.valid == false,
                "PRECONDITION: the cast was not refused: " .. tostring(res and res.reason)
            )
            assert.is_function(parked, "PRECONDITION: the ally's roll is waiting")
            State.units[defender] = nil -- defeated by something else while the die was in the air
            parked(18)

            assert.are.equal(0, count_in(State.players.player1.hand, "Alpha"), "the caster drew nothing")
            assert.are.same({ "Alpha", "Bravo" }, physical_names(), "and the deck box is untouched")
            assert.are.equal(0, #State.players.player2.hand, "the defender's seat drew nothing")
        end)
    end)

    -- =========================================================
    -- S40: the source-scan fence on Phases._draw_card.
    --
    -- The behavioural tests above cover all EIGHT converted call sites (seven
    -- printed effect arms); this is what stops a NINTH being written. Every
    -- engine file in the build is
    -- read, and the logical draw is allowed only where a mirror wraps it or
    -- where a no-Bridge fallback needs it.
    -- =========================================================
    describe("S40: the source-scan fence on Phases._draw_card", function()
        ---How many `Phases._draw_card(` call sites each file is ALLOWED to
        ---contain. Every other file in the build must contain none.
        local ALLOWED = {
            -- Bridge.draw_card's own logical half: the ONE place the pop and
            -- the physical take are coupled.
            ["lua/bridge.lua"] = 1,
            -- The mulligan's no-Bridge fallback (bidding.lua's `else` arm).
            ["lua/bidding.lua"] = 1,
            -- The definition, the refresh's no-Bridge fallback, and
            -- Phases.draw_card's own headless arm.
            ["lua/phases.lua"] = 3,
        }

        local function read(path)
            local fh = io.open(path, "r")
            assert.is_not_nil(fh, "could not read " .. path)
            local src = fh:read("*a")
            fh:close()
            return src
        end

        ---Every file the build concatenates, from lua/_build_order.txt, so a
        ---file added later is fenced without anyone remembering to list it.
        local function build_files()
            local out = {}
            for line in read("lua/_build_order.txt"):gmatch("[^\r\n]+") do
                local name = line:gsub("^%s+", ""):gsub("%s+$", "")
                if name ~= "" and not name:match("^#") then
                    table.insert(out, "lua/" .. name)
                end
            end
            return out
        end

        local function count_plain(haystack, needle)
            local n, idx = 0, 1
            while true do
                local s, e = haystack:find(needle, idx, true)
                if not s then
                    return n
                end
                n = n + 1
                idx = e + 1
            end
        end

        it("reads a build that is really there -- the anti-vacuity floor", function()
            local files = build_files()
            assert.is_true(#files >= 30, "the build order lists the whole engine, not a stub")
            for _, path in ipairs(files) do
                assert.is_true(#read(path) > 100, path .. " is empty or unreadable")
            end
            assert.are.equal(
                1,
                count_plain(read("lua/phases.lua"), "function Phases._draw_card("),
                "the definition is where the fence thinks it is"
            )
            for path, n in pairs(ALLOWED) do
                assert.is_true(n > 0, path .. " is in the allow-list for a reason")
            end
        end)

        it("allows the logical draw ONLY where a mirror wraps it or no Bridge exists", function()
            for _, path in ipairs(build_files()) do
                assert.are.equal(
                    ALLOWED[path] or 0,
                    count_plain(read(path), "Phases._draw_card("),
                    path
                        .. ": call Phases.draw_card, not Phases._draw_card -- the underscore one pops the "
                        .. "engine's list and touches no card on the table, which is CA-46."
                )
            end
        end)

        it("routes all SEVEN converted sites through Phases.draw_card -- 6 in spells.lua, 1 in legacies.lua", function()
            -- The anti-vacuity floor for the conversion itself: the count above
            -- would also be satisfied by DELETING the draws.
            -- S96: 6, not 7. Trial of Stone's "defender gone, the ally wins" draw
            -- folded into its one comparison draw when the trial went sequential
            -- (a defender the hit defeats deals 0, so the ally's owner draws there).
            -- That draw is pinned behaviourally in spells_spec (S96, no swing back).
            assert.are.equal(6, count_plain(read("lua/effects/spells.lua"), "Phases.draw_card("))
            assert.are.equal(1, count_plain(read("lua/effects/legacies.lua"), "Phases.draw_card("))
        end)
    end)

    -- =========================================================
    -- 🔴 S41 / CA-47: Choice of Brutality moved NO card on the table.
    --
    -- The resolver popped the engine's top two cards -- one into `.hand`, one
    -- into `.banish` -- and left both of them sitting in the deck box. After a
    -- single cast the box was two cards longer than the engine's list, and every
    -- later guarded shuffle for that seat refused: CA-44's shape, two cards at a
    -- time.
    --
    -- Its sibling `hunters_sense` mirrors its keep through
    -- `Phases.mirror_deck_take_to_hand` -- but that wrapper ENDS IN A SHUFFLE,
    -- which this card's printed text does not have, so the fix is Stage 1's
    -- no-shuffle mirror rather than that wrapper.
    --
    -- The two user rulings of 2026-09-14, each with its own test below:
    --  * a refused BANISH deals NO damage. The mirror repairs the card to the
    --    TOP of the deck, so it was never banished, and the damage is the
    --    banished card's cost -- there is nothing to measure it from.
    --  * a refused KEEP is repaired and beaconed, but the damage STILL stands:
    --    the banish, which the damage is measured from, really happened.
    -- =========================================================

    describe("S41 CA-47: Choice of Brutality", function()
        local KEEP = "S41 CoB Keep"
        local BANISH = "S41 CoB Banish"
        local BELOW = "S41 CoB Below"
        local GHOST = "S41 CoB Ghost"
        local DUP = "S41 CoB Twin"

        local function seed_cards()
            _G.CARD_DB[KEEP] = { card_type = "channel", name = KEEP, echo_cost = 3 }
            _G.CARD_DB[BANISH] =
                { card_type = "unit", name = BANISH, rank = "basic", echo_cost = 5, hp = 5, skills = {} }
            _G.CARD_DB[BELOW] = { card_type = "channel", name = BELOW, echo_cost = 1 }
            -- Distinct costs on purpose: a leak from the wrong card is then a
            -- different number, not a coincidence.
            _G.CARD_DB[GHOST] = { card_type = "unit", name = GHOST, rank = "basic", echo_cost = 7, hp = 5, skills = {} }
            _G.CARD_DB[DUP] = { card_type = "unit", name = DUP, rank = "basic", echo_cost = 4, hp = 5, skills = {} }
        end

        ---A hand zone per seat, far from the deck home in x and z, registered in
        ---`world` so `Bridge._place_card_obj_in_hand` can resolve one. Must run
        ---AFTER an installer, which resets `world`.
        local function install_hand_zones()
            for pk, guid in pairs({ player1 = Config.GUIDS.red_hand_zone, player2 = Config.GUIDS.blue_hand_zone }) do
                world[guid] = _tts_mock.make_object({
                    guid = guid,
                    getPosition = function()
                        return { x = (pk == "player1") and -20 or 20, y = deck_y, z = -30 }
                    end,
                })
            end
        end

        ---The argument of the LAST call named `call_name` made on `obj`.
        ---@return table|nil
        local function last_call_arg(obj, call_name)
            local found
            for _, c in ipairs((obj and obj._calls) or {}) do
                if c.name == call_name then
                    found = c.arg
                end
            end
            return found
        end

        local function spy_calls(holder, fname)
            local n = 0
            local real = holder[fname]
            holder[fname] = function(...)
                n = n + 1
                return real(...)
            end
            finally(function()
                holder[fname] = real
            end)
            return function()
                return n
            end
        end

        ---Count every call to EITHER mirror entry point. The 1-card window uses
        ---the ordered one directly; the 2-card window goes through the
        ---keep/banish wrapper.
        local function spy_mirrors()
            local a = spy_calls(Phases, "mirror_deck_keep_and_banish")
            local b = spy_calls(Phases, "mirror_deck_takes_no_shuffle")
            return function()
                return a() + b()
            end
        end

        local function caster_ready(echo)
            local caster = make_unit({ unit_id = "cob41_caster", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", "Choice of Brutality", echo or 10)
            return caster
        end

        local function enemy_at(uid)
            return make_unit({
                unit_id = uid,
                owner = "player2",
                health = 10,
                max_health = 10,
                position = { 5, 1, 5 },
            })
        end

        local function accepted(res)
            assert.is_true(
                res ~= nil and res.valid == true,
                "PRECONDITION: the cast was ACCEPTED, refused with: " .. tostring(res and res.reason)
            )
        end

        before_each(seed_cards)

        it("moves BOTH real cards out of the deck box -- neither may be left behind", function()
            install_deck({ KEEP, BANISH, BELOW })
            install_hand_zones()
            caster_ready()
            local enemy = enemy_at("cob41_e1")

            local res = Spells.play_spell("player1", "Choice of Brutality", { KEEP, enemy })

            accepted(res)
            assert.are.equal(1, count_in(State.players.player1.hand, KEEP), "PRECONDITION: the logical keep happened")
            assert.are.equal(1, count_in(State.players.player1.banish, BANISH), "PRECONDITION: the logical banish")
            assert.is_not_nil(world["dkc001"], "the KEPT card is a real object on the table now")
            assert.is_not_nil(world["dkc002"], "and so is the BANISHED one -- this is CA-47")
            assert.are.same({ BELOW }, physical_names(), "the box lost both of them")
            assert.are.same({ BELOW }, State.players.player1.deck)
            assert.are.equal(5, State.units[enemy].health, "10 - the banished card's echo cost 5")
        end)

        it("lands the banished card on the seat's banish pile, face-up, and the keep in the hand zone", function()
            install_deck({ KEEP, BANISH, BELOW })
            install_hand_zones()
            caster_ready()
            local enemy = enemy_at("cob41_e2")

            accepted(Spells.play_spell("player1", "Choice of Brutality", { KEEP, enemy }))

            assert.is_true(made_call(world["dkc002"], "setPositionSmooth"), "the banished card was actually moved")
            local banish_to = last_call_arg(world["dkc002"], "setPositionSmooth")
            assert.are.equal(23, banish_to.x, "BANISH_POSITIONS.player1 x")
            assert.are.equal(-13, banish_to.z, "BANISH_POSITIONS.player1 z")
            assert.are.equal(
                1.20,
                banish_to.y,
                "1.05 + one card of 0.15 stacking -- the logical insert runs first, so it counts itself"
            )
            -- 🔴 BY VALUE, never by the word "face-up": the discard's {0,180,0}
            -- and the banish's {0,0,0} are both YAW (z = 0 in both), so BOTH
            -- piles lie face-up and the words are the trap.
            assert.are.same({ x = 0, y = 0, z = 0 }, last_call_arg(world["dkc002"], "setRotation"))
            local keep_to = last_call_arg(world["dkc001"], "setPositionSmooth")
            assert.are.equal(-20, keep_to.x, "the kept card went to the HAND zone, not the banish pile")
            assert.are.equal(-30, keep_to.z)
        end)

        it("leaves the two decks in the SAME order, and shuffles NEITHER", function()
            -- The printed text has no shuffle. `hunters_sense`'s wrapper does,
            -- which is why this resolver could not simply borrow it.
            install_deck({ KEEP, BANISH, BELOW, "S41 CoB Tail" })
            install_hand_zones()
            local logical_shuffles = spy_logical_shuffle()
            caster_ready()
            local enemy = enemy_at("cob41_e3")

            accepted(Spells.play_spell("player1", "Choice of Brutality", { KEEP, enemy }))

            assert.are.equal(0, logical_shuffles(), "no Phases._shuffle_deck")
            assert.are.equal(0, shuffles, "and no physical shuffle either")
            assert.are.same(
                State.players.player1.deck,
                physical_names(),
                "ELEMENT-WISE and in order: with no shuffle to resync them, order agreement is the invariant"
            )
            assert.are.same({ BELOW, "S41 CoB Tail" }, physical_names())
        end)

        it("mirrors both cards out of a real 2-card deck that COLLAPSES, synchronously", function()
            install_collapsing_deck({ KEEP, BANISH })
            install_hand_zones()
            local lines = capture_prints()
            caster_ready()
            local enemy = enemy_at("cob41_e4")

            accepted(Spells.play_spell("player1", "Choice of Brutality", { KEEP, enemy }))

            assert.are.same({}, collapsed_deck_names(), "nothing is left at the deck home")
            assert.are.same({}, State.players.player1.deck)
            assert.are.equal(1, count_in(State.players.player1.banish, BANISH))
            assert.are.equal(5, State.units[enemy].health, "and the damage still lands")
            assert.is_false(any_line_matches(lines, "[Choice of Brutality]"), "nothing was refused")
            assert.is_false(any_line_matches(lines, "could not pull"), "and nothing was repaired")
        end)

        it("mirrors both cards out of a COLLAPSING deck when the callbacks land a frame later", function()
            install_collapsing_deck({ KEEP, BANISH })
            install_hand_zones()
            caster_ready()
            local enemy = enemy_at("cob41_e5")
            deferred_callbacks = true
            _tts_mock.wait_time_defer(true)
            local done = 0

            Spells.play_spell("player1", "Choice of Brutality", { KEEP, enemy }, function()
                done = done + 1
            end)

            assert.are.equal(0, done, "PRECONDITION: the first take really has not come back yet")
            assert.are.equal(10, State.units[enemy].health, "and no damage may be dealt ahead of the mirror")

            fire_parked_callbacks()

            assert.are.equal(1, done, "the spell tail runs exactly once, off the mirror's report")
            assert.are.same({}, collapsed_deck_names())
            assert.are.equal(5, State.units[enemy].health)
        end)

        it("reads the damage SIDE at dispatch, not after the mirror has reported", function()
            -- 🔴 THE ORDERING THE MIRROR MADE MATTER. Ownership is "the side at
            -- dispatch" everywhere in this file (_side_ok's doc block), and
            -- until CA-47 this resolver had nothing between the read and the
            -- damage. The mirror is the first step here that can take a frame,
            -- so a side re-read inside its callback would let a board change
            -- made WHILE THE TAKES ARE IN FLIGHT decide whether the damage
            -- lands -- exactly the answer-time drift that note rules out.
            install_collapsing_deck({ KEEP, BANISH })
            install_hand_zones()
            caster_ready()
            local enemy = enemy_at("cob41_e13")
            deferred_callbacks = true
            _tts_mock.wait_time_defer(true)
            local lines = capture_prints()

            Spells.play_spell("player1", "Choice of Brutality", { KEEP, enemy })
            assert.are.equal(10, State.units[enemy].health, "PRECONDITION: the mirror really is still in flight")

            -- The board moves under the cast.
            State.units[enemy].owner = "player1"
            fire_parked_callbacks()

            assert.are.equal(5, State.units[enemy].health, "the side was settled before the mirror ever ran")
            assert.is_false(any_line_matches(lines, "is not an enemy"), "so nothing is refused after the fact")
        end)

        it("banishes the OTHER copy when both peeked cards have the same name", function()
            -- The F1 case. `mirror_deck_keep_and_banish` claims the first match
            -- for the keep; the banish must be the second physical card, not the
            -- one already in the hand.
            install_collapsing_deck({ DUP, DUP })
            install_hand_zones()
            caster_ready()
            local enemy = enemy_at("cob41_e6")

            accepted(Spells.play_spell("player1", "Choice of Brutality", { DUP, enemy }))

            assert.are.equal(2, count_in(State.players.player1.hand, DUP) + count_in(State.players.player1.banish, DUP))
            local kept_to = last_call_arg(world["cdk001"], "setPositionSmooth")
            local banished_to = last_call_arg(world["cdk002"], "setPositionSmooth")
            assert.are.equal(-20, kept_to.x, "the first copy went to the hand zone")
            assert.are.equal(23, banished_to.x, "and the SECOND copy is the one on the banish pile")
            assert.are.same({}, collapsed_deck_names(), "both copies left the home")
            assert.are.equal(6, State.units[enemy].health, "10 - the twin's echo cost 4")
        end)

        it("a refused KEEP goes back on TOP, the banish stands, and the damage is still dealt (ruling)", function()
            -- A genuine divergence rather than a monkey-patch: the engine's list
            -- holds a card the box never had, so its take really is refused.
            install_deck({ BANISH, BELOW })
            install_hand_zones()
            State.players.player1.deck = { GHOST, BANISH, BELOW }
            local lines = capture_prints()
            caster_ready()
            local enemy = enemy_at("cob41_e7")

            accepted(Spells.play_spell("player1", "Choice of Brutality", { GHOST, enemy }))

            assert.are.equal(GHOST, State.players.player1.deck[1], "the keep is repaired to the TOP")
            assert.are.equal(0, count_in(State.players.player1.hand, GHOST), "and pulled back out of the hand")
            assert.are.equal(1, count_in(State.players.player1.banish, BANISH), "the banish stands")
            assert.are.same({ BELOW }, physical_names(), "and the banished card really left the box")
            assert.are.equal(5, State.units[enemy].health, "the damage is the BANISHED card's cost, and it is dealt")
            assert.is_true(any_line_matches(lines, "put back on top"), "and the engine says what it could not do")
        end)

        it("a refused BANISH deals NO damage, and says the echo is spent for nothing (ruling)", function()
            install_deck({ KEEP, BELOW })
            install_hand_zones()
            State.players.player1.deck = { KEEP, GHOST, BELOW }
            local lines = capture_prints()
            local damages = spy_calls(Combat, "apply_damage_seq")
            caster_ready()
            local enemy = enemy_at("cob41_e8")

            accepted(Spells.play_spell("player1", "Choice of Brutality", { KEEP, enemy }))

            assert.are.equal(10, State.units[enemy].health, "the banish never happened, so there is no cost to deal")
            assert.are.equal(0, damages(), "and the damage tail was never even entered")
            assert.are.equal(GHOST, State.players.player1.deck[1], "the card is back on top of the deck")
            assert.are.equal(0, count_in(State.players.player1.banish, GHOST), "and out of the banish pile")
            assert.are.equal(1, count_in(State.players.player1.hand, KEEP), "the keep half stands")
            assert.is_true(any_line_matches(lines, "no damage is dealt"), "and the seat is told why")
        end)

        it("completes through the backstop when a take never comes back, and deals nothing", function()
            install_deck({ KEEP, BANISH, BELOW })
            install_hand_zones()
            deck.takeObject = function()
                -- A real object handed back, and no callback. Ever.
                return _tts_mock.make_object({ guid = "never" })
            end
            _tts_mock.wait_time_defer(true)
            local damages = spy_calls(Combat, "apply_damage_seq")
            caster_ready()
            local enemy = enemy_at("cob41_e9")
            local done = 0

            Spells.play_spell("player1", "Choice of Brutality", { KEEP, enemy }, function()
                done = done + 1
            end)

            assert.are.equal(0, done, "PRECONDITION: neither take answered, so the cast is genuinely suspended")

            _tts_mock.wait_time_step() -- the keep's backstop
            _tts_mock.wait_time_step() -- the banish's

            assert.are.equal(1, done, "the spell tail must still run exactly once")
            assert.are.equal(0, damages(), "a banish that never happened deals nothing")
            assert.are.equal(10, State.units[enemy].health)
            assert.are.same({ KEEP, BANISH, BELOW }, State.players.player1.deck, "both cards repaired, in peek order")
        end)

        it("survives the mirror itself throwing: the spell tail still runs, exactly once", function()
            -- The mirror promises never to throw. If it ever does, the cast must
            -- not freeze with the ResolutionStack pushed and the card in hand --
            -- the hazard Echo of Sarstan's guarded on_done documents.
            install_deck({ KEEP, BANISH, BELOW })
            install_hand_zones()
            local real_mirror = Phases.mirror_deck_keep_and_banish
            finally(function()
                Phases.mirror_deck_keep_and_banish = real_mirror
            end)
            Phases.mirror_deck_keep_and_banish = function()
                error("a stale wrapper deep inside the mirror")
            end
            caster_ready()
            local enemy = enemy_at("cob41_e10")
            local done = 0

            assert.has_no.errors(function()
                Spells.play_spell("player1", "Choice of Brutality", { KEEP, enemy }, function()
                    done = done + 1
                end)
            end)

            assert.are.equal(1, done, "the tail ran, once")
            assert.are.equal(
                1,
                count_in(State.players.player1.discard, "Choice of Brutality"),
                "the card was discarded"
            )
        end)

        it("a 1-card window still moves the real card, and damages nobody", function()
            install_deck({ KEEP })
            install_hand_zones()
            caster_ready()
            local enemy = enemy_at("cob41_e11")

            accepted(Spells.play_spell("player1", "Choice of Brutality", { KEEP, enemy }))

            assert.are.same({}, physical_names(), "the lone card really left the box")
            assert.is_not_nil(world["dkc001"])
            assert.are.equal(1, count_in(State.players.player1.hand, KEEP))
            assert.are.equal(0, #State.players.player1.banish, "there is nothing to banish")
            assert.are.equal(10, State.units[enemy].health, "and so nothing to damage with")
        end)

        it("survives the 1-card window's mirror throwing too -- the same guard, the other arm", function()
            -- The sibling of the test above, and it needed its own: the 1-card
            -- window calls the ORDERED mirror directly, so it has a second
            -- `pcall` + `finish()` pair that the two-card test cannot reach.
            install_deck({ KEEP })
            install_hand_zones()
            local real_mirror = Phases.mirror_deck_takes_no_shuffle
            finally(function()
                Phases.mirror_deck_takes_no_shuffle = real_mirror
            end)
            Phases.mirror_deck_takes_no_shuffle = function()
                error("a stale wrapper deep inside the ordered mirror")
            end
            caster_ready()
            local enemy = enemy_at("cob41_e14")
            local done = 0

            assert.has_no.errors(function()
                Spells.play_spell("player1", "Choice of Brutality", { KEEP, enemy }, function()
                    done = done + 1
                end)
            end)

            assert.are.equal(1, done, "the tail ran, once")
            assert.are.equal(1, count_in(State.players.player1.discard, "Choice of Brutality"))
        end)

        it("never reaches the mirror on any of the three PRE-MUTATION exits", function()
            -- 🔴 "the deck is untouched" has to mean the PHYSICAL deck too. A
            -- mirror fired from a refusal arm would deal cards for a cast that
            -- did nothing.
            --
            -- 🔴 AND ALL THREE CASTS HAVE TO REACH THE RESOLVER. `give_spell`
            -- inserts exactly ONE copy of the card and `Spells.play_spell` spends
            -- it, and a second cast in the same activation is refused for
            -- "already played a channel" besides -- so casts 2 and 3 used to be
            -- turned away at the door, where `mirrors() == 0` holds whatever
            -- those exits do. Two of the three assertions could not go red.
            -- `ready_to_cast` gives each one a fresh activation and a fresh copy,
            -- and `accepted` is the proof it got in: a refused cast reports
            -- `valid == false` and never enters the resolver at all.
            install_deck({ KEEP, BANISH, BELOW })
            install_hand_zones()
            local mirrors = spy_mirrors()
            local enemy = enemy_at("cob41_e12")

            local casts = 0
            local function ready_to_cast()
                casts = casts + 1
                activate_unit(make_unit({ unit_id = "cob41_pre" .. casts, owner = "player1" }))
                give_spell("player1", "Choice of Brutality", 10)
            end

            ready_to_cast()
            accepted(Spells.play_spell("player1", "Choice of Brutality", { "Definitely Not There", enemy }))
            assert.are.equal(0, mirrors(), "a bogus keep is refused before any removal")

            State.players.player1.deck = {}
            ready_to_cast()
            accepted(Spells.play_spell("player1", "Choice of Brutality", { KEEP, enemy }))
            assert.are.equal(0, mirrors(), "an empty deck has no window to peek")

            State.players.player1.deck = { KEEP, BANISH }
            ready_to_cast()
            accepted(Spells.play_spell("player1", "Choice of Brutality", {}))
            assert.are.equal(0, mirrors(), "and no keep named at all is not a cast")

            assert.are.same({ KEEP, BANISH, BELOW }, physical_names(), "the box is untouched by all three")
            assert.are.equal(0, #State.players.player1.banish)
        end)
    end)
end)
