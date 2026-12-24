-- S81 (Stage 3 milestone 1, "Clash vs Bot"): the census fence. EVERY decision
-- type in Flow.CLASS -- the engine's own list of all 94 -- has an answer path in
-- lua/bot.lua (a specific answer, or the generic decline / first-option one),
-- and no answer-table key names a type the engine does not raise.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("bot")

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = { player2 = true }
end)

after_each(function()
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

---The census as a sorted list.
local function census()
    local out = {}
    for ty, _ in pairs(Flow.CLASS) do
        table.insert(out, ty)
    end
    table.sort(out)
    return out
end

---A minimal context per type, for the few whose specific answer needs one to
---exist at all (the engine never raises them without it).
local CONTEXT = {
    setup_bid = function()
        State.players.player2.hand = { "Drown in Oblivion" }
        return {}
    end,
    action_select_unit = function()
        return { activatable = { { unit_id = "u1" } } }
    end,
}

describe("S81 bot census -- every Flow.CLASS type has an answer path", function()
    it(
        "the census is the full engine list (100 types; S151 action_granted_charge_pick, S200 ability_choice,"
            .. " S204 optional_discard, S290 defeat_effect_order, 2026-12-23 agent_plan)",
        function()
            assert.are.equal(100, #census())
        end
    )

    it("every type has a SPECIFIC or a GENERIC entry", function()
        local missing = {}
        for _, ty in ipairs(census()) do
            if not (Bot.SPECIFIC[ty] or Bot.GENERIC[ty]) then
                table.insert(missing, ty)
            end
        end
        assert.are.same({}, missing)
    end)

    it("no answer-table key names a type outside the census (no typo answers nothing)", function()
        local stray = {}
        for ty, _ in pairs(Bot.SPECIFIC) do
            if not Flow.CLASS[ty] then
                table.insert(stray, ty)
            end
        end
        for ty, _ in pairs(Bot.GENERIC) do
            if not Flow.CLASS[ty] then
                table.insert(stray, ty)
            end
        end
        table.sort(stray)
        assert.are.same({}, stray)
    end)

    it("every type yields at least one deliverable answer for a bot-owned raise", function()
        local empty = {}
        for _, ty in ipairs(census()) do
            local ctx = CONTEXT[ty] and CONTEXT[ty]() or {}
            local d = { type = ty, player_key = "player2", context = ctx }
            local answers = Bot.decision_answers(d)
            if #answers == 0 then
                table.insert(empty, ty)
            end
            for _, a in ipairs(answers) do
                assert.is_true(
                    a.deliver ~= nil or a.value ~= nil,
                    ty .. ": an answer with neither a value nor a deliver"
                )
            end
        end
        assert.are.same({}, empty)
    end)

    it("the generic answer of a decline-shaped prompt is its decline, not a yes", function()
        local function first(ty)
            return Bot.choose({ type = ty, player_key = "player2", context = {} })
        end
        -- S92 (M5-ctl-5) FLIPPED: Persist is ALWAYS accepted (declining lets
        -- the unit die) -- the one may-prompt whose first answer is the yes.
        assert.are.same({ persist = true }, first("persist"))
        assert.are.same({ overwatch = false }, first("overwatch"))
        assert.are.same({ absorb = false }, first("damage_absorb"))
        assert.are.equal("decline", first("necrophage"))
        assert.are.equal("decline", first("cleave_attack"))
        assert.are.equal(Bot.NIL, first("swift_reaction"))
        assert.are.equal("pass", first("proactive_swift_window"))
        assert.are.equal("pass", first("initiative_bid_challenger"))
        assert.are.equal("forfeit", first("initiative_bid_holder"))
        assert.are.same({ auto = true }, first("jinx_discard"))
    end)

    it("a mandatory list prompt falls back to the first painted option", function()
        local d = {
            type = "action_select_spell_slot_card_name",
            player_key = "player2",
            context = { mandatory = true, options = { { value = "Iron Blade", label = "Iron Blade" } } },
        }
        local answers = Bot.decision_answers(d)
        -- S82 BOT2-c supersedes the M1 order here: a COMPELLED spell slot's
        -- options are answered FIRST (the first painted option), the decline
        -- behind them (S82 F-7: compelled, or the bot's own cast).
        assert.are.same({ card_name = "Iron Blade" }, answers[1].value)
        assert.are.equal("decline", answers[2].value)
    end)

    it("S82 F-7: an optional list prompt that is not the bot's own cast is declined first", function()
        local d = {
            type = "action_select_spell_slot_card_name",
            player_key = "player2",
            context = { options = { { value = "Iron Blade", label = "Iron Blade" } } },
        }
        local answers = Bot.decision_answers(d)
        assert.are.equal("decline", answers[1].value)
    end)
end)
