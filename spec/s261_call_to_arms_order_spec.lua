-- S261 (owner rule fault, 2026-12-17): Call to Arms asks in the right order.
--
-- Card: "Reveal one card at a time from the top of your deck until you reveal an item. You may play it without
-- spending echo or add it to your hand. Shuffle the rest of the cards revealed this way into your deck."
-- FAQ July 2026, CALL TO ARMS: "Can this spell equip an item to a unit that is engaged? A: No."
--
-- Until S261 the cast's walk asked "play or hand" and "equip the item to which ally?" BEFORE anything was revealed.
-- Now a seat's cast walks no question; the resolver reveals in public, then asks the caster "play <item> or add it
-- to your hand" (action_select_spell_slot_mode), then under "play" "equip <item> to which ally?"
-- (action_select_spell_target) offering only the allies that may take that item; then the rest is shuffled back.
-- An item no ally may take goes to the hand without a question. A scripted { "play", ally } is honoured as before.
--
-- Every fixture unit and card is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local CALL = "Call to Arms"
local RAIDER = "Boneclaw Raider" -- no Clumsy, no Man-at-Arms
local BOOTS = "Scout's Boots" -- an item (attachment)
local SHIELD = "Great Shield" -- an item
local FILLER = "Valorous Command" -- a channel spell (not an item)
local WARD = "Neutralizing Ward" -- the counter swift

local said
local said_with -- each line with the prompt that was up when it was printed
local real_print
local saved

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local real_prompt_action = Phases._prompt_action

before_each(function()
    _tts_mock.snapshot()
    saved = {}
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    said_with = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
        said_with[#said_with + 1] = { line = tostring(m), up = State.pending_decision and State.pending_decision.type }
    end
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    _G.printToAll = real_print
    Phases._prompt_action = real_prompt_action
    State.set_bot_driving(false)
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    State.remote_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    ResolutionStack.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function card_unit(id, owner, pos, card_name)
    card_name = card_name or RAIDER
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function count_in(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

local function wears(uid, item)
    return count_in(State.units[uid] and State.units[uid].attachments, item) > 0
end

---Every copy of `item` Red can reach: deck, hand, discard, banish, and on any unit.
local function copies(item)
    local p1 = State.players.player1
    local n = count_in(p1.deck, item) + count_in(p1.hand, item) + count_in(p1.discard, item)
    n = n + count_in(p1.banish, item)
    for _, u in pairs(State.units) do
        n = n + count_in(u.attachments, item)
    end
    return n
end

---Red's caster `c` (active), Red's ally `b` far from any enemy, a Blue Raider `e` far off. Red's deck: two
---non-items, then the Boots, then a filler. Red holds Call to Arms.
local function board(deck)
    card_unit("c", "player1", { 0, 1, 0 })
    card_unit("b", "player1", { 6, 1, 0 })
    card_unit("e", "player2", { 30, 1, 0 })
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    State.players.player1.deck = deck or { FILLER, RAIDER, BOOTS, FILLER }
    State.players.player2.deck = { FILLER, FILLER }
    State.players.player1.hand = { CALL }
    State.players.player2.hand = {}
    activate("c")
end

---The seat's door (what a click on the card in hand reaches). Returns the play_spell results seen.
local function seat_cast()
    local got = {}
    local real = Spells.play_spell
    stub(Spells, "play_spell", function(pk, name, targets, cb)
        return real(pk, name, targets, function(r)
            got[#got + 1] = r or true
            if cb then
                cb(r)
            end
        end)
    end)
    Phases._action_spell("player1", CALL, nil)
    return got
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

-- =========================================================================
-- O. The order: reveal, then the mode, then the ally
-- =========================================================================

describe("S261 O -- Call to Arms reveals first, then asks", function()
    it("O1. the cast walks no question: the reveal is public, then the mode prompt names the item", function()
        board()
        local got = seat_cast()
        local pd = State.pending_decision
        assert.is_table(pd, "a prompt after the reveal: " .. chat())
        assert.are.equal("action_select_spell_slot_mode", pd.type)
        assert.are.equal("player1", pd.player_key)
        assert.are.equal(0, #got, "the cast waits on the caster")
        -- the reveal happened BEFORE the question: the public line names every revealed card, the item last, and
        -- was printed while no Call to Arms question was up
        local s = chat()
        assert.truthy(s:find("reveals " .. FILLER .. ", " .. RAIDER .. ", " .. BOOTS, 1, true), s)
        local reveal_up = false
        for _, e in ipairs(said_with) do
            if e.line:find("reveals", 1, true) then
                reveal_up = e.up or "none"
            end
        end
        assert.are.equal("none", reveal_up, "the reveal line came before any question")
        -- the question names the item, in its prompt and in both options
        assert.truthy(pd.context.prompt:find(BOOTS, 1, true), pd.context.prompt)
        assert.are.equal(BOOTS, pd.context.revealed_item)
        local vals = {}
        for _, o in ipairs(pd.context.options) do
            vals[#vals + 1] = o.value
            assert.truthy(o.label:find(BOOTS, 1, true), o.label)
        end
        assert.are.same({ "play", "hand" }, vals)
        assert.is_true(pd.context.mandatory)
        -- nothing has moved yet: the reveal is a read
        assert.are.equal(4, #State.players.player1.deck)
    end)

    it("O2. 'play': the ally prompt names the item and offers only the legal bearers; the item is equipped", function()
        board()
        -- a third Red unit, engaged with a Blue one: not a legal bearer (FAQ: engaged -> No)
        card_unit("g", "player1", { -20, 1, 0 })
        card_unit("ge", "player2", { -18.6, 1, 0 })
        -- a fourth, carrying an item already: no free slot
        card_unit("f", "player1", { 0, 1, 12 })
        assert.is_true(EffectRegistry.equip_attachment("f", SHIELD, nil, { reason = "transfer" }) and true or false)
        Engagement.update()
        assert.is_true(Engagement.is_engaged("g"), "fixture: g is engaged")
        local got = seat_cast()
        State.resolve_decision({ card_name = "play" })
        local pd = State.pending_decision
        assert.is_table(pd, chat())
        assert.are.equal("action_select_spell_target", pd.type)
        assert.truthy(pd.context.prompt:find("equip " .. BOOTS .. " to which ally", 1, true), pd.context.prompt)
        assert.are.equal(BOOTS, pd.context.equip_aid_item)
        local ids = {}
        for _, t in ipairs(pd.context.valid_targets) do
            ids[#ids + 1] = t.unit_id
        end
        table.sort(ids)
        assert.are.same({ "b", "c" }, ids, "not the engaged g, not the full f, not the enemy")
        State.resolve_decision({ target_id = "b" })
        assert.is_true(wears("b", BOOTS), chat())
        assert.are.equal(1, #got, "the cast ends once")
        assert.is_nil(State.pending_decision)
        -- the deck: the item left it exactly once, the revealed non-items are back
        local deck = State.players.player1.deck
        assert.are.equal(3, #deck)
        assert.are.equal(0, count_in(deck, BOOTS))
        assert.are.equal(2, count_in(deck, FILLER))
        assert.are.equal(1, count_in(deck, RAIDER))
        assert.are.equal(0, count_in(State.players.player1.hand, BOOTS))
        assert.are.equal(8, State.players.player1.echo, "2 echo, the item free")
    end)

    it("O3. 'hand': the item goes to the hand, once; no ally prompt", function()
        board()
        local got = seat_cast()
        State.resolve_decision({ card_name = "hand" })
        assert.is_nil(State.pending_decision, "no ally question under 'hand'")
        assert.are.equal(1, count_in(State.players.player1.hand, BOOTS))
        assert.are.equal(0, count_in(State.players.player1.deck, BOOTS))
        assert.are.equal(3, #State.players.player1.deck)
        assert.is_false(wears("b", BOOTS) or wears("c", BOOTS))
        assert.are.equal(1, #got)
    end)

    it("O4. no ally may take the item: no question, it goes to the hand with a line", function()
        board()
        assert.is_true(EffectRegistry.equip_attachment("b", SHIELD, nil, { reason = "transfer" }) and true or false)
        assert.is_true(EffectRegistry.equip_attachment("c", SHIELD, nil, { reason = "transfer" }) and true or false)
        local got = seat_cast()
        assert.is_nil(State.pending_decision, "nothing to choose: " .. chat())
        assert.are.equal(1, count_in(State.players.player1.hand, BOOTS))
        assert.truthy(chat():find("goes to your hand", 1, true), chat())
        assert.are.equal(1, #got)
    end)

    it("O5. no item in the deck: no question, nothing moves, the cast ends (today's behaviour)", function()
        board({ FILLER, RAIDER, FILLER })
        local got = seat_cast()
        assert.is_nil(State.pending_decision)
        local deck = State.players.player1.deck
        assert.are.equal(3, #deck, "nothing left the deck (it is shuffled, as before)")
        assert.are.equal(2, count_in(deck, FILLER))
        assert.are.equal(1, count_in(deck, RAIDER))
        assert.truthy(chat():find("no item", 1, true), chat())
        assert.are.equal(1, #got)
    end)

    it("O6. the scripted door { 'play', ally } is honoured as before (no prompt)", function()
        board()
        local got = {}
        Spells.play_spell("player1", CALL, { "play", "b" }, function(r)
            got[#got + 1] = r
        end)
        assert.is_nil(State.pending_decision)
        assert.is_true(wears("b", BOOTS))
        assert.are.equal(1, #got)
    end)

    it("O7. a declined (compelled) mode re-asks; the re-prompt bound's end takes the hand, once", function()
        board()
        local got = seat_cast()
        local asked = 0
        for _ = 1, 20 do
            if pending_type() ~= "action_select_spell_slot_mode" then
                break
            end
            asked = asked + 1
            State.resolve_decision("decline")
        end
        assert.is_true(asked > 1, "a decline is asked again")
        assert.is_nil(State.pending_decision)
        assert.are.equal(1, count_in(State.players.player1.hand, BOOTS))
        assert.are.equal(1, #got)
    end)

    it("O8. the waiting seat's line is the one every caster's own spell prompt gives", function()
        board()
        seat_cast()
        local line = UI_Decision.waiting_text("player1")
        assert.is_string(line)
        assert.falsy(line:find(BOOTS, 1, true), "names nothing of the card: " .. line)
        State.resolve_decision({ card_name = "play" })
        assert.are.equal(line, UI_Decision.waiting_text("player1"), "the ally prompt reads the same")
    end)

    it("O9. the deck changes while the mode prompt is open: the answer re-reveals and asks again", function()
        board()
        local got = seat_cast()
        assert.are.equal("action_select_spell_slot_mode", pending_type())
        -- an item goes on top while Red is choosing
        table.insert(State.players.player1.deck, 1, SHIELD)
        State.resolve_decision({ card_name = "hand" })
        local s = chat()
        assert.are.equal(0, count_in(State.players.player1.hand, BOOTS), "not the Boots, silently: " .. s)
        assert.are.equal(0, count_in(State.players.player1.hand, SHIELD), "not the Shield, unasked: " .. s)
        local pd = State.pending_decision
        assert.is_table(pd, "asked again: " .. s)
        assert.are.equal("action_select_spell_slot_mode", pd.type)
        assert.are.equal(SHIELD, pd.context.revealed_item, s)
        assert.truthy(s:find("deck changed", 1, true), s)
        assert.truthy(s:find("reveals " .. SHIELD, 1, true), "the new reveal is public: " .. s)
        assert.are.equal(0, #got, "the cast still waits")
        State.resolve_decision({ card_name = "hand" })
        assert.is_nil(State.pending_decision)
        assert.are.equal(1, count_in(State.players.player1.hand, SHIELD))
        assert.are.equal(0, count_in(State.players.player1.hand, BOOTS))
        assert.are.equal(1, count_in(State.players.player1.deck, BOOTS))
        assert.are.equal(1, copies(SHIELD))
        assert.are.equal(1, copies(BOOTS))
        assert.are.equal(1, #got, "the cast ends once")
    end)

    it("O9b. the deck changes while the mode prompt is open and 'play' is answered: no ally is asked for", function()
        board()
        seat_cast()
        table.insert(State.players.player1.deck, 1, SHIELD)
        State.resolve_decision({ card_name = "play" })
        local pd = State.pending_decision
        assert.is_table(pd, chat())
        assert.are.equal("action_select_spell_slot_mode", pd.type, "the reveal is asked again, not the bearers")
        assert.are.equal(SHIELD, pd.context.revealed_item)
    end)

    it("O10. the deck changes while the ally prompt is open: nothing is equipped, the reveal is asked again", function()
        board()
        local got = seat_cast()
        State.resolve_decision({ card_name = "play" })
        assert.are.equal("action_select_spell_target", pending_type())
        table.insert(State.players.player1.deck, 1, SHIELD)
        State.resolve_decision({ target_id = "b" })
        local s = chat()
        assert.is_false(wears("b", SHIELD) or wears("b", BOOTS), "nothing equipped on a stale prompt: " .. s)
        local pd = State.pending_decision
        assert.is_table(pd, s)
        assert.are.equal("action_select_spell_slot_mode", pd.type)
        assert.are.equal(SHIELD, pd.context.revealed_item)
        State.resolve_decision({ card_name = "play" })
        assert.are.equal(SHIELD, State.pending_decision.context.equip_aid_item)
        State.resolve_decision({ target_id = "b" })
        assert.is_true(wears("b", SHIELD), chat())
        assert.are.equal(1, copies(SHIELD))
        assert.are.equal(1, copies(BOOTS))
        assert.are.equal(1, #got)
    end)

    it("O11. a declined (compelled) ally prompt re-asks; the bound's end takes the hand, once", function()
        board()
        local got = seat_cast()
        State.resolve_decision({ card_name = "play" })
        local asked = 0
        for _ = 1, 20 do
            if pending_type() ~= "action_select_spell_target" then
                break
            end
            asked = asked + 1
            State.resolve_decision("decline")
        end
        local s = chat()
        assert.is_true(asked > 1, "a decline is asked again: " .. s)
        assert.is_nil(State.pending_decision, s)
        assert.are.equal(1, count_in(State.players.player1.hand, BOOTS), s)
        assert.are.equal(1, copies(BOOTS), s)
        assert.are.equal(3, #State.players.player1.deck, s)
        assert.is_false(wears("b", BOOTS) or wears("c", BOOTS))
        assert.are.equal(1, #got)
    end)

    it("O12. the aid rows fail to build: the ally prompt still names the item; its readers cope", function()
        board()
        seat_cast()
        stub(Phases, "equip_aid_rows", function()
            error("s261 injected aid fault")
        end)
        State.resolve_decision({ card_name = "play" })
        local pd = State.pending_decision
        assert.are.equal("action_select_spell_target", pd.type)
        assert.is_nil(pd.context.equip_aid, "no rows")
        assert.are.equal(BOOTS, pd.context.equip_aid_item, "the item is named all the same")
        assert.is_nil(Bridge.equip_aid_decision(), "no aid dialog without rows")
        local ok, err = pcall(UI_Decision._show_action_select_spell_target, pd)
        assert.is_true(ok, tostring(err))
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        AV._rc = {}
        AV.cur = AV.cur or { id = 0 }
        local item = { pk = "player1", kind = "decision", decision = pd }
        local info = tostring(AV.prompt_info(item, pd, pd.context, {}))
        assert.truthy(info:find("CALL TO ARMS: revealed " .. BOOTS, 1, true), info)
        State.resolve_decision({ target_id = "b" })
        assert.is_true(wears("b", BOOTS), chat())
    end)
end)

-- =========================================================================
-- G. The guard
-- =========================================================================

describe("S261 G -- a throw in the answer's continuation still ends the cast", function()
    it("G1. the equip throws after the ally is picked: reported, the cast ends once", function()
        board()
        local got = seat_cast()
        State.resolve_decision({ card_name = "play" })
        stub(EffectRegistry, "equip_attachment", function()
            error("s261 injected engine error")
        end)
        State.resolve_decision({ target_id = "b" })
        local s = chat()
        assert.truthy(s:find("[Engine] Call to Arms failed", 1, true), s)
        assert.are.equal(1, #got, "the cast ends once: " .. s)
        assert.is_nil(State.pending_decision)
        assert.are.equal(0, ResolutionStack.depth())
        -- S261 review: the popped item is not lost -- the card's alternative, the hand; exactly one copy exists
        assert.are.equal(1, copies(BOOTS), "exactly one copy of the item: " .. s)
        assert.are.equal(1, count_in(State.players.player1.hand, BOOTS), s)
        assert.are.equal(3, #State.players.player1.deck, "the revealed non-items are back: " .. s)
    end)

    it("G2. the hand branch throws: reported, the cast ends once", function()
        board()
        local got = seat_cast()
        stub(Phases, "mirror_deck_take_to_hand", function()
            error("s261 injected engine error")
        end)
        State.resolve_decision({ card_name = "hand" })
        local s = chat()
        assert.truthy(s:find("[Engine] Call to Arms failed", 1, true), s)
        assert.are.equal(1, #got, s)
        assert.is_nil(State.pending_decision)
        assert.are.equal(1, copies(BOOTS), "exactly one copy of the item: " .. s)
        assert.are.equal(1, count_in(State.players.player1.hand, BOOTS), s)
    end)
end)

-- =========================================================================
-- P. The other paths
-- =========================================================================

describe("S261 P -- cancel, replay, free cast, reload, agent seat, bot seat", function()
    it("P1. a countered cast reveals nothing and asks nothing", function()
        board()
        State.players.player2.hand = { WARD }
        local got = seat_cast()
        assert.are.equal("swift_reaction", pending_type(), "fixture: Blue is offered the counter")
        State.resolve_decision({ card_name = WARD })
        assert.are.equal(1, #got)
        assert.is_true(got[1].cancelled, "fixture: countered")
        assert.is_nil(State.pending_decision)
        assert.falsy(chat():find("reveals", 1, true), chat())
        assert.are.equal(4, #State.players.player1.deck)
        assert.are.equal(0, count_in(State.players.player1.hand, BOOTS))
    end)

    it("P2. Mystic Reverberation never replays Call to Arms", function()
        assert.are.equal("refused", MysticReverberation.CLASS[CALL])
    end)

    it("P3. a free cast from the discard (Spells.cast_from_discard) asks after the reveal and finishes once", function()
        board()
        State.players.player1.hand = {}
        State.players.player1.discard = { CALL }
        local done = {}
        Spells.cast_from_discard("player1", "player1", CALL, { source = "test", free = true }, function(r)
            done[#done + 1] = r
        end)
        assert.are.equal("action_select_spell_slot_mode", pending_type(), chat())
        State.resolve_decision({ card_name = "play" })
        State.resolve_decision({ target_id = "c" })
        assert.is_true(wears("c", BOOTS), chat())
        assert.are.equal(1, #done)
        assert.is_true(done[1].valid)
        assert.are.equal(10, State.players.player1.echo, "free")
    end)

    ---Save with the open prompt, reload into a fresh VM (the s73_f3 seam), settle.
    local function reload()
        Phases._prompt_action = real_prompt_action
        local rec = Flow.capture()
        local data = State.serialize()
        Bridge._pending_spell_drop = nil
        Phases._move_continuation = nil
        SpellsSwift.clear_open_reaction()
        Spells._open_tails = {}
        ResolutionStack.reset()
        Flow._record = nil
        State.init()
        State.deserialize(data)
        Flow.load_record(rec)
        Flow.settle_logical()
        Flow.rehydrate_after_load()
    end

    it("P4. a reload with the mode prompt open: the card is discarded, the item goes to the hand", function()
        board()
        seat_cast()
        assert.are.equal("action_select_spell_slot_mode", pending_type())
        reload()
        local p1 = State.players.player1
        local s = chat()
        assert.are.equal(0, count_in(p1.hand, CALL))
        assert.are.equal(1, count_in(p1.discard, CALL), "the paid card reached the discard")
        assert.are.equal(8, p1.echo, "the echo stays spent")
        -- the card's alternative: the item to the hand, the rest shuffled back
        assert.are.equal(1, count_in(p1.hand, BOOTS), s)
        assert.are.equal(1, copies(BOOTS), s)
        assert.are.equal(3, #p1.deck, s)
        assert.are.equal(2, count_in(p1.deck, FILLER), s)
        assert.are.equal(1, count_in(p1.deck, RAIDER), s)
        assert.truthy(s:find("Call to Arms question", 1, true) and s:find("goes to the hand", 1, true), s)
    end)

    it("P4b. a reload with the ally prompt open: the item goes to the hand, nothing is equipped", function()
        board()
        seat_cast()
        State.resolve_decision({ card_name = "play" })
        assert.are.equal("action_select_spell_target", pending_type())
        reload()
        local p1 = State.players.player1
        local s = chat()
        assert.are.equal(1, count_in(p1.discard, CALL), s)
        assert.are.equal(1, count_in(p1.hand, BOOTS), s)
        assert.are.equal(1, copies(BOOTS), s)
        assert.are.equal(3, #p1.deck, s)
        assert.is_false(wears("b", BOOTS) or wears("c", BOOTS))
    end)

    it("P4c. a cast that has answered leaves nothing behind for a later reload", function()
        board()
        seat_cast()
        State.resolve_decision({ card_name = "hand" })
        assert.is_nil(State.pending_decision)
        reload()
        local p1 = State.players.player1
        assert.are.equal(1, count_in(p1.hand, BOOTS), chat())
        assert.are.equal(1, copies(BOOTS), chat())
    end)

    it("P5. the agent seat: both prompts list answerable options and the info names the item and its text", function()
        board()
        local got = seat_cast()
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        AV._rc = {}
        AV.cur = AV.cur or { id = 0 }
        local pd = State.pending_decision
        local item = { pk = "player1", kind = "decision", decision = pd }
        local info = tostring(AV.prompt_info(item, pd, pd.context, {}))
        assert.truthy(info:find("CALL TO ARMS: revealed " .. BOOTS, 1, true), info)
        local text = CARD_DB[BOOTS].ability_text
        if type(text) == "string" and text ~= "" then
            assert.truthy(info:find(text, 1, true), info)
        end
        assert.falsy(info:find("no item is revealed yet", 1, true), info)
        local play = nil
        for _, o in ipairs(AV.options(item)) do
            if type(o.send) == "table" and o.send.card_name == "play" then
                play = o
            end
        end
        assert.is_table(play, "a 'play' row")
        State.resolve_decision(play.send)
        local pd2 = State.pending_decision
        assert.are.equal("action_select_spell_target", pd2.type)
        local item2 = { pk = "player1", kind = "decision", decision = pd2 }
        local info2 = tostring(AV.prompt_info(item2, pd2, pd2.context, {}))
        assert.truthy(info2:find("CALL TO ARMS: revealed " .. BOOTS, 1, true), info2)
        -- a row answers with its own `send`, or (a bot answer row) with the answer list's value at `i`
        local function response_of(o)
            if o.send ~= nil then
                return o.send
            end
            local a = o.i and AV.cur.list and AV.cur.list[o.i]
            return type(a) == "table" and a.value or nil
        end
        local opts2 = AV.options(item2)
        local pick = nil
        for _, o in ipairs(opts2) do
            local r = response_of(o)
            if type(r) == "table" and (r.target_id == "b" or (type(r.targets) == "table" and r.targets[1] == "b")) then
                pick = r
            end
        end
        assert.are.equal(2, #opts2, "one row per legal bearer: " .. AV.json(opts2))
        assert.is_table(pick, "a row for b: " .. AV.json(opts2))
        State.resolve_decision(pick)
        assert.is_true(wears("b", BOOTS), chat())
        assert.are.equal(1, #got)
    end)

    it(
        "P5b. the other seat's journal: the cast, then the reveal and the choice, then the equip (no held walk)",
        function()
            -- the reveal questions are asked INSIDE a played cast (on_spell_played fired), so they are no cast start
            -- (s170 R1's CAST_STARTS): the journal's walk sees the played card and shows each answer at once
            board()
            dofile("lua/agent_view.lua")
            local AV = AgentView
            AV.C.me = "player2"
            AV._rc = {}
            AV.journal_ensure()
            Phases._prompt_action = real_prompt_action
            Phases._prompt_action()
            assert.are.equal("action_choose_action", pending_type())
            UI_Decision.resolve({ action = "spell", card_name = CALL })
            assert.are.equal("action_select_spell_slot_mode", pending_type())
            UI_Decision.resolve({ card_name = "play" })
            assert.are.equal("action_select_spell_target", pending_type())
            UI_Decision.resolve({ target_id = "b" })
            local ev = table.concat(AV.journal_events("player2"), "\n")
            local cast_at = ev:find("casts " .. CALL, 1, true)
            local reveal_at = ev:find("Call to Arms reveals " .. FILLER .. ", " .. RAIDER .. ", " .. BOOTS, 1, true)
            local pick_at = ev:find("action select spell target:", 1, true)
            local equip_at = ev:find("equips " .. BOOTS, 1, true)
            assert.truthy(cast_at, ev)
            assert.truthy(reveal_at and reveal_at > cast_at, "the reveal and the choice follow the cast: " .. ev)
            assert.truthy(ev:find(BOOTS .. "; Play", 1, true), "the option taken (the line is cut for length): " .. ev)
            assert.truthy(pick_at and pick_at > reveal_at, ev)
            assert.truthy(equip_at, ev)
            assert.falsy(ev:find("{walk=", 1, true), "no cast walk is held: " .. ev)
            assert.is_true(wears("b", BOOTS))
        end
    )

    it("P6. a Hard bot seat casts Call to Arms through its own door and the cast finishes", function()
        card_unit("me", "player2", { 0, 1, 0 })
        card_unit("ally", "player2", { 2.5, 1, 0 })
        card_unit("foe", "player1", { 20, 1, 20 })
        State.players.player2.hand = { CALL }
        State.players.player2.echo = 20
        State.players.player2.deck = { RAIDER, BOOTS, FILLER }
        State.bot_players = { player2 = true }
        Bot._levels = {}
        Bot.TUNE_OFF = {}
        Bot.stop()
        Bot.start()
        Bot.stop()
        local pace = Bot.PACE_TICKS
        Bot.PACE_TICKS = 0
        finally(function()
            Bot.PACE_TICKS = pace
            Bot.stop()
            Bot._levels = {}
        end)
        Bot.set_level("player2", "hard")
        -- the loop drives the seat: the resolver's two prompts are raised and the bot's own answer code answers them
        State.set_bot_driving(true)
        stub(Bridge, "show_spell_target_buttons", function() end)
        stub(Bridge, "clear_unit_buttons", function() end)
        activate("me")
        Phases._prompt_action = real_prompt_action
        Phases._prompt_action()
        local cast_done = false
        for _ = 1, 60 do
            if count_in(State.players.player2.discard, CALL) > 0 then
                cast_done = true
                break
            end
            Bot._cooldown = 0
            Bot.tick()
        end
        local s = chat()
        assert.is_true(cast_done, "the cast reached the discard: " .. s)
        assert.is_true(wears("me", BOOTS) or wears("ally", BOOTS), "the item went on a bearer: " .. s)
        assert.are.equal(0, count_in(State.players.player2.deck, BOOTS))
        assert.is_true(pending_type() == nil or pending_type() == "action_choose_action", tostring(pending_type()))
    end)

    -- S261 follow-up: no first-bearer shortcut for a bot seat without the loop: the questions are raised for it
    -- as the walk raised them before S261, so the bot's own answer code (a Hard plan's bearer) answers them
    -- (spec/s100_bot_seeker_b_spec.lua "the planned bearer ...").
    it("P7. a bot seat without the loop is asked the same questions (nothing picks for the bot)", function()
        board()
        State.bot_players = { player1 = true }
        State.set_bot_driving(false)
        local got = seat_cast()
        assert.are.equal("action_select_spell_slot_mode", pending_type(), chat())
        assert.are.equal("player1", State.pending_decision.player_key)
        assert.is_false(wears("b", BOOTS) or wears("c", BOOTS))
        State.resolve_decision({ card_name = "play" })
        assert.are.equal("action_select_spell_target", pending_type())
        State.resolve_decision({ target_id = "c" })
        assert.is_true(wears("c", BOOTS), chat())
        assert.are.equal(1, #got)
    end)
end)
