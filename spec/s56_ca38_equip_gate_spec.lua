-- S56 / CA-38 — the equip door gets an unimplemented-skill gate (lenient).
--
-- The defect (as of S56): `Spells.can_play_spell` refuses a data-only pack spell
-- (`def.effect == "unimplemented"`) BEFORE any echo is spent, but the item door
-- had no equivalent. Expiatrine Scourge (Penance 2) and Myrkosian Magnifier
-- (Arcane Precision 1 + Clean Strike 1) cost 2 echo, consume a hand card and an
-- attachment slot, grant skills with ZERO engine code, print "equips X on Y
-- (echo: 2)" — and hand the opponent +2 mastery on the bearer's defeat. Oskarite
-- Blade grants Power 1 (real) + Reap 2 (no code). `EffectRegistry.has_skill`
-- lied on all three, and `Phases._get_equip_targets` returned a legal, non-empty
-- list for a card the engine cannot honour.
--
-- Owner choice (plan mode, 2026-10-04): LENIENT. A fully-dead attachment is
-- refused pre-charge with the spell-side line; a partially-implemented one
-- equips, grants ONLY its implemented skills, and prints one line naming the
-- skill that is not implemented.
--
-- Contract G24 (docs/architecture/engine_contracts.md). Four play doors:
-- deploy drop, Reforge, Barter, Call to Arms. Everything else (`swap`,
-- `transfer`, `rollback`, Everkeep, `_reequip_snapshot`) is a re-equip of an
-- item that is already in play and stays SILENT.
--
-- S75: Arcane Precision, Clean Strike and Reap now have engine code, so the
-- Magnifier and the Blade equip WHOLE in the real game (s75_p1 / s75_p2 prove
-- that). This fence's claims are about the GATE, which keys off the
-- DECLARATION (`UNIMPLEMENTED_SKILLS`), not off the code -- so the behavioural
-- examples below rebuild the audited shapes honestly: on the same three REAL
-- attachment rows, with the dead names re-DECLARED for the example only
-- (`declare_fixture_dead`, restored after every example). Penance is in the set
-- too -- a no-op today (it is still really declared) -- so the fixture survives
-- the batch that gives Penance code. The real declaration itself is measured
-- by the "declaration" examples, which run unpatched.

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

describe("S56 / CA-38: the equip door's unimplemented-skill gate", function()
    -- The three REAL rows the audit named, plus a known-good one. Real rows,
    -- deliberately: the whole point of CA-38 is what the engine does with the
    -- cards that are actually in the deck boxes.
    -- DEAD / DEAD2 / PARTIAL are dead / dead / partial only UNDER the fixture
    -- declaration below (S75: Arcane Precision, Clean Strike, Reap have code).
    local DEAD = "Expiatrine Scourge" -- Penance 2, 2 echo
    local DEAD2 = "Myrkosian Magnifier" -- Arcane Precision 1 + Clean Strike 1, 2 echo
    local PARTIAL = "Oskarite Blade" -- Power 1 (never declared dead) + Reap 2, 2 echo
    local GOOD = "Avakran Flute" -- Battle Cry 1 (real), 1 echo
    local FILLER = "Twin Flames" -- a real basic channel, deck ballast

    -- The fixture declaration (S75). Every name the three audited cards print
    -- that the S56 fence treated as dead. Declaring a name with code as dead is
    -- exactly what the gate reads (attachment_implementation, the grant loop and
    -- the four doors all key off UNIMPLEMENTED_SKILLS, never off the code), so
    -- the shapes are the audited ones on the audited rows. Restored after EVERY
    -- example, whether or not the example patched, TWICE over: by
    -- restore_declaration() in the after_each below, and by
    -- _tts_mock.restore(), which itself restores EffectRegistry.UNIMPLEMENTED_SKILLS.
    local FIXTURE_DEAD = { "Penance", "Arcane Precision", "Clean Strike", "Reap" }
    local saved_decl = nil

    local function declare_fixture_dead()
        if saved_decl == nil then
            saved_decl = {}
            for _, sn in ipairs(FIXTURE_DEAD) do
                saved_decl[sn] = EffectRegistry.UNIMPLEMENTED_SKILLS[sn] or false
            end
        end
        for _, sn in ipairs(FIXTURE_DEAD) do
            EffectRegistry.UNIMPLEMENTED_SKILLS[sn] = true
        end
    end

    local function restore_declaration()
        if saved_decl ~= nil then
            for sn, v in pairs(saved_decl) do
                EffectRegistry.UNIMPLEMENTED_SKILLS[sn] = v or nil
            end
            saved_decl = nil
        end
    end

    -- Real unit row with no Clumsy on the UNIT itself (make_unit does not copy
    -- the card's skills — Arcane Sentinel's own row carries Clumsy, which would
    -- refuse every equip; same choice s42_barter_collapse_spec makes).
    local BEARER_CARD = "Arcane Sentinel"
    -- Reforge alone has a rank gate (item rank <= unit rank); the Blade is
    -- elite, so its Reforge bearer must be too. S164 (delegated ruling 31): the
    -- rank is the CASTER's -- July 2026 FAQ, REFORGE: "Does this ability consider
    -- the rank of the unit using this ability or the one equipping the item ...?
    -- A: The unit using this ability." So the SMITH is elite as well as the target.
    local ELITE_CARD = "Akhenzan Shieldmage"

    ---Every printToAll message, in order.
    local said

    ---@param needle string
    ---@return integer
    local function count_said(needle)
        local n = 0
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find(needle, 1, true) then
                n = n + 1
            end
        end
        return n
    end

    ---@param list string[]
    ---@param name string
    ---@return integer
    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list or {}) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    ---@param uid string
    ---@param owner string
    ---@param opts? table
    ---@return string uid
    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("guid_" .. uid),
            card_name = opts.card_name or BEARER_CARD,
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = opts.max_health or 20,
            max_health = opts.max_health or 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = opts.stats or { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = opts.max_health or 20 },
            skills = opts.skills or {},
        }
        return uid
    end

    ---Does `unit.skills` carry an entry for `name`? Separate from has_skill:
    ---the serialized list is what survives a save/load and what a HUD paints.
    ---@param uid string
    ---@param name string
    ---@return boolean
    local function unit_lists_skill(uid, name)
        for _, s in ipairs(State.units[uid].skills or {}) do
            if (type(s) == "table" and s.name == name) or s == name then
                return true
            end
        end
        return false
    end

    before_each(function()
        State.init()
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
        State.players.player1.echo = 10
        State.players.player2.echo = 10

        Bridge._deck_guids = { player1 = nil, player2 = nil }
        Bridge._deck_objects = {}
        Bridge._in_flight_take_guids = {}
        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        Bridge.show_spell_target_buttons = function() end
        Bridge.show_attack_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
        Bridge.move_card_to_attachment_slot = function() end
        Bridge.hide_reinforcement_anchors = function() end

        said = {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return {}
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        restore_declaration()
    end)

    -- =========================================================
    -- 1. The declaration and the predicate (lua/effects/registry.lua)
    -- =========================================================
    describe("the declaration", function()
        it("every CARD_DB unit / seeker / attachment skill is implemented XOR declared unimplemented", function()
            -- The self-checking half of the declaration: a name in neither set
            -- is a skill the engine has not decided about; a name in both is a
            -- declaration that contradicts the code. Either way the offender is
            -- printed, so the fix is one line in the right place.
            --
            -- Relics are walked too (review R-S56 drift #10): the grant loop's
            -- skip is not relic-gated, so a relic printing an undeclared name
            -- would otherwise be granted inert with nothing to catch it.
            local neither, both, checked = {}, {}, {}
            for name, card in pairs(CARD_DB) do
                local t = card.card_type
                if (t == "unit" or t == "seeker" or t == "attachment" or t == "relic") and card.skills then
                    for _, skill in ipairs(card.skills) do
                        local sn = type(skill) == "table" and skill.name or skill
                        if not checked[sn] then
                            checked[sn] = true
                            local impl = EffectRegistry.is_skill_implemented(sn) and true or false
                            local declared = EffectRegistry.UNIMPLEMENTED_SKILLS[sn] and true or false
                            if impl and declared then
                                table.insert(both, sn .. " (on " .. name .. ")")
                            elseif not impl and not declared then
                                table.insert(neither, sn .. " (on " .. name .. ")")
                            end
                        end
                    end
                end
            end
            table.sort(neither)
            table.sort(both)
            if #neither > 0 then
                print("Skills in NEITHER set: " .. table.concat(neither, ", "))
            end
            if #both > 0 then
                print("Skills in BOTH sets: " .. table.concat(both, ", "))
            end
            assert.are.same({}, neither, "a skill the engine has not decided about")
            assert.are.same({}, both, "a declaration that contradicts the code")

            -- And no PHANTOMS (review R-S56 drift #11): every name in either set
            -- is printed on some card the walk saw. A declaration for a skill
            -- no card carries is a line that can never be deleted for the right
            -- reason, and a BUILTIN entry nobody prints is a claim nobody tests.
            local phantoms = {}
            for sn in pairs(EffectRegistry.UNIMPLEMENTED_SKILLS) do
                if not checked[sn] then
                    table.insert(phantoms, "UNIMPLEMENTED: " .. sn)
                end
            end
            for sn in pairs(EffectRegistry.BUILTIN_SKILLS) do
                if not checked[sn] then
                    table.insert(phantoms, "BUILTIN: " .. sn)
                end
            end
            table.sort(phantoms)
            assert.are.same({}, phantoms, "a declared name printed on no card")
        end)

        it(
            "UNIMPLEMENTED_SKILLS and BUILTIN_SKILLS are disjoint, and BUILTIN names nothing a DEFINITIONS table names",
            function()
                -- Without this the fence above could be satisfied by listing a name
                -- in both tables — `is_skill_implemented` ORs BUILTIN in, so the XOR
                -- would read "implemented" for a name also declared dead.
                local overlap = {}
                for name in pairs(EffectRegistry.UNIMPLEMENTED_SKILLS) do
                    if EffectRegistry.BUILTIN_SKILLS[name] then
                        table.insert(overlap, name)
                    end
                end
                assert.are.same({}, overlap, "a name declared both built-in and unimplemented")

                -- BUILTIN is for has_skill-checked skills that NO table defines. A
                -- name that a DEFINITIONS table already owns belongs to that table,
                -- not here — listing it twice is how a later removal from the real
                -- table goes unnoticed.
                local shadowed = {}
                for name in pairs(EffectRegistry.BUILTIN_SKILLS) do
                    if
                        (StatMods.DEFINITIONS and StatMods.DEFINITIONS[name])
                        or (Templates.DEFINITIONS and Templates.DEFINITIONS[name])
                        or (APSkills.DEFINITIONS and APSkills.DEFINITIONS[name])
                    then
                        table.insert(shadowed, name)
                    end
                end
                table.sort(shadowed)
                assert.are.same({}, shadowed, "BUILTIN names already owned by a DEFINITIONS table")
            end
        )

        it("declares every zero-code name the S29/S34 census found, and nothing with code", function()
            -- The item-side twin of the twelve bare `effect = "unimplemented"`
            -- spell defs: implementing one later = delete its line. Relocate was
            -- a candidate for having grown code since S53; the grep says no.
            -- (Mystic Reverberation left this list in S73: it has engine code now,
            -- lua/effects/mystic_reverberation.lua. Necrophage left it in S74:
            -- lua/effects/necrophage.lua. Eight left it in S75: Arcane
            -- Precision, Aura of Swarm, Expertise in effects/stat_mods.lua;
            -- Clean Strike, Reap, Triumphant, Mockery, Repelled in
            -- effects/templates.lua + combat.lua. S76 AMENDED: six left it in
            -- S76 -- Feign Opening, Fervor, Focused Blast, Overrun, Relocate and
            -- Soul Tithe are APSkills.DEFINITIONS rows with resolvers in
            -- effects/skills.lua -- so "the grep says no" above about Relocate
            -- is historical. Penance left it the same session: Combat.offer_penance
            -- + templates.lua `penance`. Convoke Fallen left it in S77:
            -- lua/effects/convoke.lua + combat.lua's successor seam.)
            -- S77: the last five left (Catalyst in effects/spells.lua; Command
            -- Beast, Sentinel, Unleash in effects/templates.lua + phases.lua's
            -- reactive charge; Convoke Fallen in effects/convoke.lua). The
            -- declaration is EMPTY; the behavioural examples above re-declare
            -- their fixtures (declare_fixture_dead).
            local left = {}
            for sn in pairs(EffectRegistry.UNIMPLEMENTED_SKILLS) do
                table.insert(left, sn)
            end
            table.sort(left)
            assert.are.same({}, left, "no printed skill is declared unimplemented after S77")
            -- And the real ones stay real.
            local real = {
                "Power",
                "Battle Cry",
                "Reforge",
                "Clumsy",
                "Man-at-Arms",
                "Flying",
                "Shield Wall",
                "Mystic Reverberation", -- S73
                "Necrophage", -- S74
                "Arcane Precision", -- S75
                "Aura of Swarm", -- S75
                "Expertise", -- S75
                "Clean Strike", -- S75
                "Reap", -- S75
                "Triumphant", -- S75
                "Mockery", -- S75
                "Repelled", -- S75
                "Penance", -- S76
                "Feign Opening", -- S76
                "Fervor", -- S76
                "Focused Blast", -- S76
                "Overrun", -- S76
                "Relocate", -- S76
                "Soul Tithe", -- S76
                "Convoke Fallen", -- S77
                "Catalyst", -- S77
                "Command Beast", -- S77
                "Sentinel", -- S77
                "Unleash", -- S77
                "Heavy", -- S205 (Movement.heavy_ignores)
            }
            for _, sn in ipairs(real) do
                assert.is_truthy(EffectRegistry.is_skill_implemented(sn), sn .. " must read as implemented")
                assert.is_nil(EffectRegistry.UNIMPLEMENTED_SKILLS[sn], sn .. " must not be declared unimplemented")
            end
        end)

        it(
            "every BUILTIN name is READ somewhere in engine code (verifier A3: BUILTIN cannot launder a dead name)",
            function()
                -- The XOR fence accepts a name in BUILTIN as implemented, so moving a
                -- dead name from UNIMPLEMENTED into BUILTIN would pass it. This
                -- source scan is the mechanical half: every BUILTIN name must appear
                -- as a quoted string in some engine module OTHER than the card DBs,
                -- the registry's own declaration and the test harness. Read from
                -- the tree busted runs in (the repo root or a full copy of it).
                local files = {
                    "lua/actions.lua",
                    "lua/bridge.lua",
                    "lua/combat.lua",
                    "lua/endgame.lua",
                    "lua/engagement.lua",
                    "lua/movement.lua",
                    "lua/phases.lua",
                    "lua/terrain.lua",
                    "lua/ui.lua",
                    "lua/effects/legacies.lua",
                    "lua/effects/spells.lua",
                    "lua/effects/spells_swift.lua",
                    "lua/effects/templates.lua",
                    "lua/effects/skills.lua",
                    "lua/effects/stat_mods.lua",
                    "lua/effects/mystic_reverberation.lua", -- S73
                    "lua/effects/necrophage.lua", -- S74
                    "lua/effects/convoke.lua", -- S77
                }
                local corpus = {}
                for _, path in ipairs(files) do
                    local f = io.open(path, "r")
                    assert.is_not_nil(
                        f,
                        "could not open " .. path .. " -- run busted from the repo root (or a full copy)"
                    )
                    corpus[#corpus + 1] = f:read("*a")
                    f:close()
                end
                -- registry.lua too, but with its declaration blocks cut out, so the
                -- declaration cannot satisfy its own fence.
                local reg = io.open("lua/effects/registry.lua", "r")
                assert.is_not_nil(reg)
                local reg_src = reg:read("*a")
                reg:close()
                local cut = reg_src:gsub("EffectRegistry%.UNIMPLEMENTED_SKILLS = {.-\n}", "")
                cut = cut:gsub("EffectRegistry%.BUILTIN_SKILLS = {.-\n}", "")
                corpus[#corpus + 1] = cut
                local all = table.concat(corpus, "\n")

                local unread = {}
                for name in pairs(EffectRegistry.BUILTIN_SKILLS) do
                    if not all:find('"' .. name .. '"', 1, true) then
                        table.insert(unread, name)
                    end
                end
                table.sort(unread)
                assert.are.same({}, unread, "BUILTIN names no engine module reads -- they belong in UNIMPLEMENTED")

                -- And the control: a declared-dead name is read NOWHERE in those
                -- modules (the registry's declaration block is cut out above).
                local read_somewhere = {}
                for name in pairs(EffectRegistry.UNIMPLEMENTED_SKILLS) do
                    if all:find('"' .. name .. '"', 1, true) then
                        table.insert(read_somewhere, name)
                    end
                end
                table.sort(read_somewhere)
                assert.are.same(
                    {},
                    read_somewhere,
                    "declared-dead names that some engine module quotes -- delete the line"
                )
            end
        )

        it("attachment_implementation pins the three audited cards and a known-good one", function()
            -- THE Stage-3 legality primitive. `dead` = has skills and NONE is
            -- implemented; `missing` = the names the grant loop will skip;
            -- `granted` = the names it will grant.
            --
            -- S75: the REAL declaration first (unpatched) -- the Magnifier and
            -- the Blade equip whole now -- then the audited shapes under the
            -- fixture declaration, which is what the rest of this file uses.
            local real_mag = EffectRegistry.attachment_implementation(DEAD2)
            assert.is_false(real_mag.dead, "really: the Magnifier has code for both skills now")
            assert.are.same({}, real_mag.missing)
            assert.are.same({ "Arcane Precision", "Clean Strike" }, real_mag.granted)
            local real_blade = EffectRegistry.attachment_implementation(PARTIAL)
            assert.are.same({}, real_blade.missing, "really: the Blade grants Reap now")
            assert.are.same({ "Power", "Reap" }, real_blade.granted)

            declare_fixture_dead() -- the fixture declaration (see FIXTURE_DEAD)
            local scourge = EffectRegistry.attachment_implementation(DEAD)
            assert.is_true(scourge.dead, DEAD .. " is dead")
            assert.are.same({ "Penance" }, scourge.missing)
            assert.are.same({}, scourge.granted)

            local magnifier = EffectRegistry.attachment_implementation(DEAD2)
            assert.is_true(magnifier.dead, DEAD2 .. " is dead")
            assert.are.same({ "Arcane Precision", "Clean Strike" }, magnifier.missing)

            local blade = EffectRegistry.attachment_implementation(PARTIAL)
            assert.is_false(blade.dead, PARTIAL .. " is partial, not dead")
            assert.are.same({ "Reap" }, blade.missing)
            assert.are.same({ "Power" }, blade.granted)

            local flute = EffectRegistry.attachment_implementation(GOOD)
            assert.is_false(flute.dead)
            assert.are.same({}, flute.missing)
            assert.are.same({ "Battle Cry" }, flute.granted)

            -- A card with no skills at all is not dead — there is nothing it
            -- promised that the engine cannot honour.
            _G.CARD_DB["S56 Plain"] = { card_type = "attachment", name = "S56 Plain", echo_cost = 1, skills = {} }
            local plain = EffectRegistry.attachment_implementation("S56 Plain")
            assert.is_false(plain.dead)
            assert.are.same({}, plain.missing)
            _G.CARD_DB["S56 Plain"] = nil

            -- Unknown card: not dead either (the doors' own "not in CARD_DB"
            -- arms own that refusal), but say so in the shape.
            local nothing = EffectRegistry.attachment_implementation("No Such Card")
            assert.is_false(nothing.dead)
        end)
    end)

    -- =========================================================
    -- 2. The grant loop (EffectRegistry.equip_attachment)
    -- =========================================================
    describe("the grant loop", function()
        -- S75: every example in this describe runs under the fixture declaration
        -- (DEAD / DEAD2 dead, PARTIAL partial -- see FIXTURE_DEAD); restored by
        -- the outer after_each.
        before_each(function()
            declare_fixture_dead()
        end)

        it("a PLAY of a partial card grants only its implemented skill, and says so once", function()
            local u = make_unit("s56_u", "player1")
            local pow_before = Combat.effective_stat(u, "pow_mod")

            local ok, reason = EffectRegistry.equip_attachment(u, PARTIAL, nil, { reason = "play" })

            assert.is_true(ok, "the partial card EQUIPS (refused with: " .. tostring(reason) .. ")")
            assert.are.same({ PARTIAL }, State.units[u].attachments)
            assert.are.equal(1, EffectRegistry.has_skill(u, "Power"), "Power 1 is real and granted")
            assert.are.equal(pow_before + 1, Combat.effective_stat(u, "pow_mod"), "and it does its job")
            assert.is_falsy(EffectRegistry.has_skill(u, "Reap"), "has_skill must not lie about Reap")
            assert.is_false(unit_lists_skill(u, "Reap"), "and no Reap entry is written to unit.skills")
            assert.are.equal(1, count_said("Reap 2 is not implemented"), "exactly one line names the dead skill")
            assert.are.equal(0, count_said("BUG"), "a partial card is not a door failure")
        end)

        it("the partial line is SILENT on a non-play re-equip (transfer / snapshot paths)", function()
            -- Everkeep, transfer_attachments, rollback and _reequip_snapshot all
            -- re-equip items already in play; announcing there would re-announce
            -- on every save-load.
            local a = make_unit("s56_a", "player1")
            local b = make_unit("s56_b", "player1", { position = { 3, 1, 0 } })
            assert.is_true(EffectRegistry.equip_attachment(a, PARTIAL, nil, { reason = "play" }))
            said = {}

            local moved = EffectRegistry.transfer_attachments(a, b)

            assert.are.equal(1, #moved, "the Blade moved")
            assert.are.same({ PARTIAL }, State.units[b].attachments)
            assert.are.equal(1, EffectRegistry.has_skill(b, "Power"))
            assert.is_falsy(EffectRegistry.has_skill(b, "Reap"), "still no Reap on the receiver")
            assert.is_false(unit_lists_skill(b, "Reap"))
            assert.are.equal(0, count_said("not implemented"), "nothing said on a transfer")

            -- And the explicit non-play reasons, one by one.
            said = {}
            local c = make_unit("s56_c", "player1", { position = { 6, 1, 0 } })
            for _, r in ipairs({ "transfer", "swap", "rollback", "returned" }) do
                EffectRegistry.unequip_attachment(c, PARTIAL, nil, { reason = "transfer" })
                assert.is_true(EffectRegistry.equip_attachment(c, PARTIAL, nil, { reason = r }), r)
                assert.is_falsy(EffectRegistry.has_skill(c, "Reap"), "no Reap under reason " .. r)
            end
            assert.are.equal(0, count_said("not implemented"), "nothing said under any non-play reason")
        end)

        it("BACKSTOP: a PLAY of a DEAD card is refused with the spell-side reason and the BUG line", function()
            -- Mirrors `_resolvers["unimplemented"]` (spells.lua): no door should
            -- reach the registry with a dead card and reason "play" — each door
            -- refuses pre-charge — so if one does, confess loudly rather than
            -- silently equipping a card that does nothing.
            local u = make_unit("s56_u", "player1")

            local ok, reason = EffectRegistry.equip_attachment(u, DEAD, nil, { reason = "play" })

            assert.is_false(ok)
            assert.are.equal("not implemented in the engine yet", reason)
            assert.are.same({}, State.units[u].attachments, "nothing was inserted")
            assert.is_falsy(EffectRegistry.has_skill(u, "Penance"))
            assert.are.equal(1, count_said("BUG"), "the door-skipped-the-gate beacon")
            assert.are.equal(1, count_said("skipped the equip gate"))
        end)

        it("a nil reason defaults to play, so the backstop fires for a bare two-arg equip too", function()
            -- `_item_reason(nil, "play")` — the pre-S43 default. A spec or a
            -- driver that equips a dead card with no opts is a play.
            local u = make_unit("s56_u", "player1")
            local ok = EffectRegistry.equip_attachment(u, DEAD2)
            assert.is_false(ok)
            assert.are.same({}, State.units[u].attachments)
        end)

        it("a NON-play equip of a DEAD card equips silently and grants nothing", function()
            -- A dead item already in play (a pre-S56 save, a transfer from a
            -- defeated bearer) must still be carried: it occupies the slot and
            -- counts for mastery on defeat. It just does nothing — honestly.
            local u = make_unit("s56_u", "player1")

            local ok, reason = EffectRegistry.equip_attachment(u, DEAD, nil, { reason = "transfer" })

            assert.is_true(ok, "equips under transfer (refused with: " .. tostring(reason) .. ")")
            assert.are.same({ DEAD }, State.units[u].attachments)
            assert.is_falsy(EffectRegistry.has_skill(u, "Penance"), "has_skill stays honest")
            assert.is_false(unit_lists_skill(u, "Penance"))
            assert.are.equal(0, #said, "and not one line is printed")
        end)
    end)

    -- =========================================================
    -- 3. The deploy door (Phases._deploy_equip_drop / _execute / _get_equip_targets)
    -- =========================================================
    describe("the deploy door", function()
        -- S75: every example in this describe runs under the fixture declaration
        -- (DEAD / DEAD2 dead, PARTIAL partial -- see FIXTURE_DEAD); restored by
        -- the outer after_each.
        before_each(function()
            declare_fixture_dead()
        end)

        local saved_ui
        before_each(function()
            saved_ui = _G.UI_Engine
            _G.UI_Engine = { update = function() end, show = function() end }
            State.current_phase = "deploy"
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
                swapped = { player1 = {}, player2 = {} },
            }
        end)
        after_each(function()
            _G.UI_Engine = saved_ui
        end)

        it("_deploy_equip_drop refuses a DEAD card pre-charge: echo kept, card kept, prompt re-raised", function()
            local u = make_unit("s56_bearer", "player1")
            -- GOOD beside it: a hand of ONLY dead cards auto-skips the panel
            -- (the example further down), and this one needs the panel up.
            State.players.player1.hand = { DEAD, GOOD }
            State.players.player1.echo = 10
            Phases._prompt_deploy_equip("player1")
            assert.are.equal("deploy_equip_select", State.pending_decision.type, "precondition: the panel is up")
            -- Verifier B5: with the panel still live the "re-raised" assertion
            -- below would be vacuous. Clear it, so the refusal has to raise it.
            State.pending_decision = nil
            -- Verifier B4: the PHYSICAL half -- the card object the seat dropped
            -- must be sent back to the hand zone.
            local returned_objs = {}
            Bridge.return_bid_card_to_hand = function(_pk, obj)
                table.insert(returned_objs, obj)
            end
            local card_obj = {
                getGUID = function()
                    return "s56_scourge_card"
                end,
            }

            Phases._deploy_equip_drop("player1", DEAD, card_obj)

            assert.are.equal(1, #returned_objs, "the dropped card object went back to the hand zone")
            assert.are.equal(card_obj, returned_objs[1])
            assert.are.equal(10, State.players.player1.echo, "nothing was charged")
            assert.are.equal(1, count_in(State.players.player1.hand, DEAD), "the card is still in the hand")
            assert.are.same({}, State.units[u].attachments, "nothing was equipped")
            assert.is_falsy(EffectRegistry.has_skill(u, "Penance"))
            assert.are.equal(1, count_said("Cannot equip " .. DEAD .. ": not implemented in the engine yet"))
            assert.are.equal(0, count_said("BUG"), "the DOOR refused, not the backstop")
            assert.are.equal(
                "deploy_equip_select",
                State.pending_decision and State.pending_decision.type,
                "the equip-select prompt is re-raised"
            )
            assert.are.equal(0, #State._decision_queue, "one panel, not two (S43 drop-path shape)")
        end)

        it("_deploy_equip_execute refuses a DEAD card before the hand removal and the debit", function()
            -- The `play_spell` re-runs `can_play_spell` pattern: the execute
            -- step is reachable from the target callback and must not trust
            -- that the drop step ran the gate.
            local u = make_unit("s56_bearer", "player1")
            State.players.player1.hand = { DEAD2, GOOD }
            State.players.player1.echo = 10

            Phases._deploy_equip_execute("player1", DEAD2, u, nil)

            assert.are.equal(10, State.players.player1.echo)
            assert.are.equal(1, count_in(State.players.player1.hand, DEAD2))
            assert.are.same({}, State.units[u].attachments)
            assert.are.equal(1, count_said("Cannot equip " .. DEAD2 .. ": not implemented in the engine yet"))
            assert.are.equal(0, count_said("BUG"))
            assert.are.equal(0, count_said("equips"), "no success line")
            assert.are.equal("deploy_equip_select", State.pending_decision and State.pending_decision.type)
        end)

        it("_get_equip_targets is EMPTY for a dead card and says why; non-empty for a partial one", function()
            -- The bot's legal set. A dead item has no legal bearer, however many
            -- units have a free slot.
            make_unit("s56_bearer", "player1")
            make_unit("s56_bearer2", "player1", { position = { 5, 1, 0 } })
            Engagement.update()

            local dead_targets, why = Phases._get_equip_targets("player1", DEAD, { deploy_phase = true })
            assert.are.same({}, dead_targets)
            assert.are.equal("not implemented in the engine yet", why)

            local partial_targets = Phases._get_equip_targets("player1", PARTIAL, { deploy_phase = true })
            assert.are.equal(2, #partial_targets, "a partial card has every ordinary bearer")

            local good_targets = Phases._get_equip_targets("player1", GOOD, { deploy_phase = true })
            assert.are.equal(2, #good_targets)
        end)

        it("a hand holding ONLY dead attachments auto-skips the equip step (review R-S56 doors #1)", function()
            -- `_prompt_deploy_equip`'s auto-skip exists so a seat with nothing
            -- to do is not shown a panel; a hand of only dead cards has nothing
            -- to do either -- every drop ends in the refusal and the same panel
            -- again. So the seat is handed off exactly as an empty hand is.
            make_unit("s56_bearer", "player1")
            State.players.player1.hand = { DEAD, DEAD2 }

            Phases._prompt_deploy_equip("player1")

            assert.are.equal("deploy_select", State.pending_decision and State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key, "the seat was handed off")
        end)

        it("a hand holding a PARTIAL attachment still gets the equip prompt", function()
            -- The differential for the one above: a partial card IS playable.
            make_unit("s56_bearer", "player1")
            State.players.player1.hand = { DEAD, PARTIAL }

            Phases._prompt_deploy_equip("player1")

            assert.are.equal("deploy_equip_select", State.pending_decision and State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.is_true(State.pending_decision.context.has_attachment)
        end)

        it("a PARTIAL card goes through the whole deploy door: echo -2, both lines, has_skill honest", function()
            local u = make_unit("s56_bearer", "player1")
            State.players.player1.hand = { PARTIAL }
            State.players.player1.echo = 10
            local pow_before = Combat.effective_stat(u, "pow_mod")

            Phases._deploy_equip_execute("player1", PARTIAL, u, nil)

            assert.are.equal(8, State.players.player1.echo, "the Blade costs 2")
            assert.are.equal(0, count_in(State.players.player1.hand, PARTIAL), "it left the hand")
            assert.are.same({ PARTIAL }, State.units[u].attachments)
            assert.are.equal(1, EffectRegistry.has_skill(u, "Power"))
            assert.are.equal(pow_before + 1, Combat.effective_stat(u, "pow_mod"))
            assert.is_falsy(EffectRegistry.has_skill(u, "Reap"))
            assert.are.equal(1, count_said("equips " .. PARTIAL .. " on"), "the ordinary success line still prints")
            assert.are.equal(1, count_said("Reap 2 is not implemented"), "beside exactly one not-implemented line")
            assert.are.equal(0, count_said("Cannot equip"))
        end)
    end)

    -- =========================================================
    -- 4. Reforge (phases.lua picker + skills.lua resolver)
    -- =========================================================
    describe("Reforge", function()
        -- S75: every example in this describe runs under the fixture declaration
        -- (DEAD / DEAD2 dead, PARTIAL partial -- see FIXTURE_DEAD); restored by
        -- the outer after_each.
        before_each(function()
            declare_fixture_dead()
        end)

        it("_valid_discard_attachments omits a dead item and lists a partial one", function()
            State.players.player1.discard = { DEAD, PARTIAL, FILLER, DEAD2 }
            local names = {}
            for _, e in ipairs(Phases._valid_discard_attachments("player1")) do
                table.insert(names, e.name)
            end
            assert.are.same({ PARTIAL }, names)
        end)

        it("a discard holding ONLY dead items says so, not 'no attachments' (review R-S56 doors #6)", function()
            local smith = make_unit("s56_smith", "player1", {
                skills = { { name = "Reforge", level = 1 } },
            })
            EffectRegistry.register_unit_skills(smith)
            Engagement.update()
            Actions.begin_activation(smith)
            State.players.player1.discard = { DEAD, DEAD2 }

            Phases._prompt_skill_reforge_item(smith, "Reforge", APSkills.DEFINITIONS["Reforge"])

            assert.are.equal(0, count_said("No attachments in discard"), "there ARE attachments in the discard")
            assert.are.equal(
                1,
                count_said("not implemented in the engine yet"),
                "and the line says why none is offered"
            )
            assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
        end)

        it("a discard holding NO attachments keeps the old line", function()
            local smith = make_unit("s56_smith", "player1", {
                skills = { { name = "Reforge", level = 1 } },
            })
            EffectRegistry.register_unit_skills(smith)
            Engagement.update()
            Actions.begin_activation(smith)
            State.players.player1.discard = { FILLER }

            Phases._prompt_skill_reforge_item(smith, "Reforge", APSkills.DEFINITIONS["Reforge"])

            assert.are.equal(1, count_said("No attachments in discard"))
            assert.are.equal(0, count_said("not implemented"))
        end)

        it("a scripted use_skill naming a dead item is refused and the AP refunded, discard untouched", function()
            local smith = make_unit("s56_smith", "player1", {
                card_name = ELITE_CARD, -- ruling 31: the caster's rank gates (see ELITE_CARD)
                skills = { { name = "Reforge", level = 1 } },
            })
            EffectRegistry.register_unit_skills(smith)
            -- Elite bearer: the Blade is elite and Reforge's rank gate is real.
            local target = make_unit("s56_target", "player1", { position = { 3, 1, 0 }, card_name = ELITE_CARD })
            Engagement.update()
            Actions.begin_activation(smith)
            local ap_before = State.current_activation.ap
            State.players.player1.discard = { DEAD }

            local result
            APSkills.use_skill(smith, "Reforge", { DEAD, target }, function(r)
                result = r
            end)

            assert.is_not_nil(result)
            assert.is_false(result.valid)
            assert.are.equal("not implemented in the engine yet", result.reason)
            assert.are.equal(ap_before, State.current_activation.ap, "the AP came back")
            assert.are.same({ DEAD }, State.players.player1.discard, "the discard is untouched")
            assert.are.same({}, State.units[target].attachments)
            assert.are.equal(0, count_said("BUG"))
        end)

        it("a refused EQUIP inside Reforge puts the card back in the discard and refuses (verifier C1)", function()
            -- Pre-existing (review D4): the resolver discarded `equip_attachment`'s
            -- return, so a refused equip (Clumsy / full slot / the S56 backstop)
            -- removed the card from the discard, docked it nowhere and reported
            -- success -- the one play door where the backstop DESTROYED the card.
            local smith = make_unit("s56_smith", "player1", {
                card_name = ELITE_CARD, -- ruling 31: the caster's rank gates, so the refusal is the full slot's
                skills = { { name = "Reforge", level = 1 } },
            })
            EffectRegistry.register_unit_skills(smith)
            local target = make_unit("s56_target", "player1", { position = { 3, 1, 0 }, card_name = ELITE_CARD })
            -- Fill the target's item slot so the equip is refused by the registry.
            assert.is_true(EffectRegistry.equip_attachment(target, GOOD, nil, { reason = "play" }))
            said = {}
            Engagement.update()
            Actions.begin_activation(smith)
            local ap_before = State.current_activation.ap
            State.players.player1.discard = { PARTIAL }

            local result
            APSkills.use_skill(smith, "Reforge", { PARTIAL, target }, function(r)
                result = r
            end)

            assert.is_not_nil(result)
            assert.is_false(result.valid, "a refused equip is a refused skill")
            assert.are.equal("item slot full", result.reason)
            assert.are.same({ PARTIAL }, State.players.player1.discard, "the card is back in the discard")
            assert.are.same({ GOOD }, State.units[target].attachments)
            assert.are.equal(ap_before, State.current_activation.ap, "and the AP came back")
        end)

        it("a scripted use_skill naming a PARTIAL item equips it, with the one line", function()
            local smith = make_unit("s56_smith", "player1", {
                card_name = ELITE_CARD, -- ruling 31: the caster's rank gates (see ELITE_CARD)
                skills = { { name = "Reforge", level = 1 } },
            })
            EffectRegistry.register_unit_skills(smith)
            local target = make_unit("s56_target", "player1", { position = { 3, 1, 0 }, card_name = ELITE_CARD })
            Engagement.update()
            Actions.begin_activation(smith)
            State.players.player1.discard = { PARTIAL }

            local result
            APSkills.use_skill(smith, "Reforge", { PARTIAL, target }, function(r)
                result = r
            end)

            assert.is_true(
                result ~= nil and result.valid == true,
                "refused with: " .. tostring(result and result.reason)
            )
            assert.are.same({ PARTIAL }, State.units[target].attachments)
            assert.is_falsy(EffectRegistry.has_skill(target, "Reap"))
            assert.are.equal(1, EffectRegistry.has_skill(target, "Power"))
            assert.are.equal(1, count_said("Reap 2 is not implemented"))
        end)
    end)

    -- =========================================================
    -- 5. Barter (spells.lua slot-1 filter + resolver)
    -- =========================================================
    describe("Barter", function()
        -- S75: every example in this describe runs under the fixture declaration
        -- (DEAD / DEAD2 dead, PARTIAL partial -- see FIXTURE_DEAD); restored by
        -- the outer after_each.
        before_each(function()
            declare_fixture_dead()
        end)

        it("slot-1 card_filter prunes a dead item and keeps a partial one", function()
            local filter = Spells.DEFINITIONS["Barter"].target_slots[1].card_filter
            assert.is_false(filter(CARD_DB[DEAD]))
            assert.is_false(filter(CARD_DB[DEAD2]))
            assert.is_true(filter(CARD_DB[PARTIAL]))
            assert.is_true(filter(CARD_DB[GOOD]))
            assert.is_false(filter(CARD_DB[FILLER]), "and a spell is still not an item")
        end)

        it("the dead-item arm sits BEFORE the swap: a worn item stays worn (verifier D5)", function()
            -- The fixture that bites: the bearer's slot is FULL, so a swap plan
            -- would return its worn item to the deck. The arm must refuse before
            -- `_barter_swap_plan` and before the unequip, or the worn item is
            -- gone to the deck for a tutor that never happens.
            local caster = make_unit("s56_caster", "player1")
            local ally = make_unit("s56_ally", "player1", { position = { 10, 1, 0 } })
            assert.is_true(EffectRegistry.equip_attachment(ally, GOOD, nil, { reason = "play" }), "precondition: worn")
            said = {}
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { DEAD, FILLER }
            State.players.player1.hand = { "Barter" }

            local res = Spells.play_spell("player1", "Barter", { DEAD, ally })

            assert.is_true(res ~= nil and res.valid == true, "refused with: " .. tostring(res and res.reason))
            assert.are.same({ GOOD }, State.units[ally].attachments, "the worn item never came off")
            assert.are.equal(0, count_in(State.players.player1.deck, GOOD), "and never reached the deck")
            assert.are.equal(1, count_in(State.players.player1.deck, DEAD), "the dead item stays in the deck")
            assert.are.equal(1, count_said("not implemented"))
        end)

        it(
            "the dead-item arm sits BEFORE the ownership arm: an enemy bearer + a dead item says 'not implemented'",
            function()
                local caster = make_unit("s56_caster", "player1")
                local enemy = make_unit("s56_enemy", "player2", { position = { 10, 1, 0 } })
                Engagement.update()
                Actions.begin_activation(caster)
                State.players.player1.deck = { DEAD, FILLER }
                State.players.player1.hand = { "Barter" }

                Spells.play_spell("player1", "Barter", { DEAD, enemy })

                assert.are.equal(1, count_said("not implemented"))
                assert.are.equal(
                    0,
                    count_said("not your ally"),
                    "the item is refused before the bearer is even looked at"
                )
                assert.are.same({}, State.units[enemy].attachments)
            end
        )

        it("the scripted resolver refuses a dead item AFTER the charge: bearer and deck untouched", function()
            -- Post-charge, as Barter's five existing refusal arms are: the only
            -- pre-charge point is the picker filter, and a scripted cast that
            -- names a dead item has walked past it.
            local caster = make_unit("s56_caster", "player1")
            local ally = make_unit("s56_ally", "player1", { position = { 10, 1, 0 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { DEAD, FILLER }
            State.players.player1.hand = { "Barter" }
            State.players.player1.echo = 10

            local res = Spells.play_spell("player1", "Barter", { DEAD, ally })

            assert.is_true(
                res ~= nil and res.valid == true,
                "the CAST is accepted (refused with: " .. tostring(res and res.reason) .. ")"
            )
            assert.are.equal(9, State.players.player1.echo, "Barter's 1 echo is spent — the arm is post-charge")
            assert.are.same({}, State.units[ally].attachments, "the bearer took nothing")
            assert.is_falsy(EffectRegistry.has_skill(ally, "Penance"))
            assert.are.equal(1, count_in(State.players.player1.deck, DEAD), "the item stays in the deck")
            assert.are.equal(1, count_said("not implemented"), "one line says why")
            assert.are.equal(0, count_said("BUG"))
        end)
    end)

    -- =========================================================
    -- 6. Call to Arms (spells.lua)
    -- =========================================================
    describe("Call to Arms", function()
        -- S75: every example in this describe runs under the fixture declaration
        -- (DEAD / DEAD2 dead, PARTIAL partial -- see FIXTURE_DEAD); restored by
        -- the outer after_each.
        before_each(function()
            declare_fixture_dead()
        end)

        it("a revealed DEAD attachment goes to the hand with one line, and is never equipped", function()
            -- The card itself offers the hand route ("or add it to your hand"),
            -- so this is the card's own text, not a refusal.
            local caster = make_unit("s56_caster", "player1")
            local ally = make_unit("s56_ally", "player1", { position = { 10, 1, 0 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { DEAD, FILLER }
            State.players.player1.hand = { "Call to Arms" }
            State.players.player1.echo = 10

            local res = Spells.play_spell("player1", "Call to Arms", { "play", ally })

            assert.is_true(res ~= nil and res.valid == true, "refused with: " .. tostring(res and res.reason))
            assert.are.same({}, State.units[ally].attachments, "not equipped")
            assert.is_falsy(EffectRegistry.has_skill(ally, "Penance"))
            assert.are.equal(1, count_in(State.players.player1.hand, DEAD), "it landed in the hand")
            assert.are.equal(0, count_in(State.players.player1.deck, DEAD), "and left the deck")
            assert.are.equal(1, count_said("not implemented"), "one line says why")
            assert.are.equal(0, count_said("BUG"))
        end)

        it("choice 'hand' with a dead item on top takes the card quietly -- no spurious line (verifier D7)", function()
            local caster = make_unit("s56_caster", "player1")
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { DEAD, FILLER }
            State.players.player1.hand = { "Call to Arms" }

            local res = Spells.play_spell("player1", "Call to Arms", { "hand" })

            assert.is_true(res ~= nil and res.valid == true, "refused with: " .. tostring(res and res.reason))
            assert.are.equal(1, count_in(State.players.player1.hand, DEAD), "it landed in the hand")
            assert.are.equal(0, count_said("not implemented"), "the seat chose the hand; nothing to explain")
        end)

        it("a revealed PARTIAL attachment still equips under play, with the one line", function()
            local caster = make_unit("s56_caster", "player1")
            local ally = make_unit("s56_ally", "player1", { position = { 10, 1, 0 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { PARTIAL, FILLER }
            State.players.player1.hand = { "Call to Arms" }

            local res = Spells.play_spell("player1", "Call to Arms", { "play", ally })

            assert.is_true(res ~= nil and res.valid == true, "refused with: " .. tostring(res and res.reason))
            assert.are.same({ PARTIAL }, State.units[ally].attachments)
            assert.is_falsy(EffectRegistry.has_skill(ally, "Reap"))
            assert.are.equal(1, count_said("Reap 2 is not implemented"))
        end)
    end)
end)
