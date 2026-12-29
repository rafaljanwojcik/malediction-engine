-- Combat: attack validation, resolution, damage, defeat for the Malediction engine.
-- Depends on: Config, State, Events, Movement, Engagement, CARD_DB, HudCompat.

Combat = {}

-- Test override: set to a number to force the next roll_die result.
-- Set _die_override_persist = true to keep the override across multiple rolls.
Combat._die_override = nil
Combat._die_override_persist = false

-- S132: unit_id -> the damage context that last took that unit to 0 health
-- (written at Combat.apply_damage's health write, taken by process_defeat).
Combat._lethal_ctx = {}
-- S236 (owner's ruling 2026-12-10): unit_id -> the seat whose SPELL took that
-- unit to 0 health (the casting seat). process_defeat reads it as the defeat's
-- `killer_owner` when no unit is the killer, so "whenever you defeat an enemy"
-- (Call the Fallen, Liastrum Transmuter) fires after a spell kill. No unit is
-- named the killer: `killer_id` stays nil.
Combat._lethal_caster = {}

---S257: unit ids whose Heart / Reaper's Edge choice is being asked (a re-entry
---guard; not saved: a reload loses the prompt and the unit is defeated again).
Combat._heart_asking = {}

---S266: unit ids whose `on_before_defeat` drain is open (Last Wail's offer and
---the spirit's action), a re-entry guard like `_heart_asking`; and unit ids whose
---drain has finished, so the re-entered defeat does not fire it a second time.
---Neither is saved (the drain is a closure a reload loses anyway).
Combat._pre_defeat_asking = {}
Combat._before_defeat_done = {}

---S284: unit id -> card name of a unit removed by its defeat (process_defeat),
---so the line for an attack whose attacker fell can name it and say "defeated".
---S289: also what tells an attacker removed by its defeat (its attack's damage,
---Devastate / Rend included, is not dealt: Combat.attacker_fallen,
---Templates.attack_riders) from one removed without a defeat (dealt). Not saved:
---after a reload an attacker missing from it counts as removed, not defeated.
Combat._defeated_card = {}

---S266: "before removing it from the battlefield" -- the one door for an effect
---that acts when a unit IS DEFEATED but before anything of the defeat happens
---(Last Wail: legacies.lua). Fires `on_before_defeat` with a continuations
---channel; when a handler queued something, the drain runs it and then calls
---`proceed` once, and this returns true. With nothing queued it returns false
---and `proceed` is NOT called (the caller goes on inline).
---Every defeat that can wait reaches this: Combat.process_defeat's async arm
---(which covers every spell, swift, skill and attack defeat that passes an
---on_complete) and Gift of Flesh (its own defeat, spells.lua).
---@param unit_id string
---@param killer_id string|nil
---@param proceed fun()
---@return boolean asked
function Combat.offer_before_defeat(unit_id, killer_id, proceed)
    local unit = State.units[unit_id]
    if not unit or Combat._before_defeat_done[unit_id] or Combat._pre_defeat_asking[unit_id] then
        return false
    end
    local payload = {
        unit_id = unit_id,
        killer_id = killer_id,
        owner = unit.owner,
        card_name = unit.card_name,
        continuations = {},
    }
    Events.fire("on_before_defeat", payload)
    if #payload.continuations == 0 then
        return false
    end
    Combat._pre_defeat_asking[unit_id] = true
    Events.drain_continuations(payload.continuations, function()
        Combat._pre_defeat_asking[unit_id] = nil
        -- Only while the unit is still there: a unit removed meanwhile (a
        -- retaliation finished it some other way) leaves no stale mark.
        if State.units[unit_id] then
            Combat._before_defeat_done[unit_id] = true
        end
        proceed()
    end, "on_before_defeat")
    return true
end

---S236: the seat that cast the spell dealing `context`'s damage: the caster a
---payload names (Retribution: `source_context.caster`), else the resolving
---spell frame's seat (the frame _record_spell_effect wrote to). nil for damage
---that is not a spell's.
---@param context table
---@param frame table|nil
---@return string|nil
function Combat.spell_caster_of(context, frame)
    if type(context) ~= "table" or context.source ~= "spell" then
        return nil
    end
    local sc = context.source_context
    if type(sc) == "table" and (sc.caster == "player1" or sc.caster == "player2") then
        return sc.caster
    end
    local fc = type(frame) == "table" and type(frame.context) == "table" and frame.context.player_key or nil
    if fc == "player1" or fc == "player2" then
        return fc
    end
    return nil
end

-- =========================================================
-- POW parsing
-- =========================================================

---Parse a POW string "X/Y" into hit and graze components.
---@param pow_string string|nil e.g. "5/2"
---@return table {hit=number, graze=number}
function Combat.parse_pow(pow_string)
    if pow_string == nil or pow_string == "-" then
        return { hit = 0, graze = 0 }
    end
    local h, g = string.match(tostring(pow_string), "(%d+)/(%d+)")
    if h and g then
        return { hit = tonumber(h), graze = tonumber(g) }
    end
    return { hit = 0, graze = 0 }
end

-- =========================================================
-- effective_stat
-- =========================================================

-- Engine stat name -> the printed card's key (CARD_DB[name].stats). The
-- virtual stat pow_mod is never printed and so is absent here.
local PRINTED_STAT_KEY = {
    acc = "accuracy",
    def = "defense",
    spd = "speed",
    rng = "range",
    hp = "health",
    pow_hit = "power_hit",
    pow_graze = "power_graze",
}

---Is this stat printed "–" (null) on the unit's card? game_rules.md §5 + FAQ:
---a null stat can never be used and no effect can alter it (a printed 0 CAN
---be raised). bridge.lua's _map_card_stats collapses a missing range /
---accuracy / power to 0 in unit.stats, so only the printed card (CARD_DB)
---can tell a null from a 0.
---
---True when the unit exists and EITHER
---  * its own unit.stats carries an explicit "-" for the stat (unit.stats.pow
---    == "-" for pow_hit / pow_graze) -- production never emits "-" (the
---    bridge maps to numbers), but a fixture or a future data path may, and it
---    means the same thing as a printed null; OR
---  * its card_name is in CARD_DB, that entry has a `stats` table, and the
---    mapped key is absent from it (ruling R-S52-6: a fixture without a
---    `stats` table, or a unit not in CARD_DB, is NOT judged null from the DB).
---The virtual stats pow_mod and bonus_damage, and unknown names: false.
---@param unit_id string
---@param stat_name string engine name: "acc"|"def"|"spd"|"rng"|"hp"|"pow_hit"|"pow_graze"
---@return boolean
function Combat.printed_stat_is_null(unit_id, stat_name)
    local key = PRINTED_STAT_KEY[stat_name]
    if not key then
        return false
    end
    local unit = State.units[unit_id]
    if not unit then
        return false
    end
    if type(unit.stats) == "table" then
        local raw_key = (stat_name == "pow_hit" or stat_name == "pow_graze") and "pow" or stat_name
        if unit.stats[raw_key] == "-" then
            return true
        end
    end
    local card = CARD_DB and CARD_DB[unit.card_name]
    if not card or type(card.stats) ~= "table" then
        return false
    end
    return card.stats[key] == nil
end

---S216 (Graft): a probe lease, VM only (never saved): `{ unit_id, lease }` while a candidate check asks "what could
---this unit do with that stat" (APSkills.graft_ally_ok). nil otherwise.
Combat._lease_probe = nil

---S216 (Graft, Mad Jonru stage 6): the stat `unit_id` uses instead of its printed one, or nil. A lease rides an open
---grant entry of the live activation (`entry.stat_lease = { stat = "acc"|"pow"|"rng"|"spd", value, hit, graze }`,
---ended by `entry.lease_done`), so it is saved with the activation and ends with it on every path. "pow" answers
---both pow_hit and pow_graze. The probe (Combat._lease_probe) answers first.
---@param unit_id string
---@param stat_name string
---@return number|nil
function Combat.stat_lease(unit_id, stat_name)
    local function read(lease)
        if type(lease) ~= "table" then
            return nil
        end
        if lease.stat == "pow" then
            if stat_name == "pow_hit" then
                return tonumber(lease.hit)
            elseif stat_name == "pow_graze" then
                return tonumber(lease.graze)
            end
            return nil
        end
        if lease.stat == stat_name then
            return tonumber(lease.value)
        end
        return nil
    end
    local probe = Combat._lease_probe
    if type(probe) == "table" and probe.unit_id == unit_id then
        return read(probe.lease)
    end
    local act = State.current_activation
    local list = type(act) == "table" and act.granted_actions or nil
    if type(list) ~= "table" then
        return nil
    end
    for _, e in ipairs(list) do
        if type(e) == "table" and e.unit_id == unit_id and e.stat_lease ~= nil and not e.lease_done then
            local v = read(e.stat_lease)
            if v ~= nil then
                return v
            end
        end
    end
    return nil
end

---Return the effective value of a stat for a unit.
---Fires the on_compute_stat pipeline so registered modifiers can adjust the
---value -- EXCEPT for a stat the unit's card prints as null
---(Combat.printed_stat_is_null): that returns 0 and the pipeline is never
---consulted, so no effect (Range on Hunter's Bow, a spell buff, ...) can
---alter it (S53 CA-29, game_rules.md §5 + FAQ). A stat printed 0 still runs
---the pipeline and can be raised.
---@param unit_id string
---@param stat_name string "acc"|"def"|"spd"|"rng"|"pow_hit"|"pow_graze"|"pow_mod"|"bonus_damage"|"hp"
---@param context? table {attack_type?, attacker_id?, defender_id?, preview?, result_type?}
---       (result_type is set only for resolve_attack's bonus_damage read)
---@return number
function Combat.effective_stat(unit_id, stat_name, context)
    local unit = State.units[unit_id]
    if not unit then
        return 0
    end
    context = context or {}

    local base
    if stat_name == "pow_hit" or stat_name == "pow_graze" then
        local pow = Combat.parse_pow(unit.stats and unit.stats.pow)
        base = (stat_name == "pow_hit") and pow.hit or pow.graze
    elseif stat_name == "pow_mod" or stat_name == "bonus_damage" then
        base = 0 -- virtual stats: accumulated POW modifiers / named bonus damage
    else
        base = unit.stats and unit.stats[stat_name]
    end

    -- An absent stat (a stationary unit's spd = nil) reads 0.
    if base == nil then
        return 0
    end

    -- S53 CA-29: a printed-null stat reads 0 at runtime (the bridge maps the
    -- missing key to 0), so the check above cannot see it. Short-circuit it
    -- here, BEFORE the pipeline, so no modifier can raise it. This is also
    -- where an explicit "-" in unit.stats lands (printed_stat_is_null reads
    -- it), which is why the old `base == "-"` arm above was dropped.
    if Combat.printed_stat_is_null(unit_id, stat_name) then
        return 0
    end

    -- S216 (Graft, ruling 4): a leased stat REPLACES the unit's printed value for the grant's action; every
    -- modifier below still applies to it. A printed-null stat stays 0 above (no effect alters it).
    local leased = Combat.stat_lease(unit_id, stat_name)
    if leased ~= nil then
        base = leased
    end

    -- Phase 2D: fire on_compute_stat pipeline for stat modifiers
    local payload = Events.fire_pipeline("on_compute_stat", {
        unit_id = unit_id,
        stat_name = stat_name,
        base = base,
        value = base,
        context = context,
    })

    return payload.value
end

-- =========================================================
-- Attack validation
-- =========================================================

---Does this unit's PRINTED card carry melee stats at all? (The null-stat term
---only -- no Ranged Only, no target, no range.)
---
---S52 CA-27, §5: a unit whose printed card has EITHER a null accuracy OR a
---null power cannot declare a melee attack (ruling R-S52-6: a null stat
---forbids any action using it, and a melee attack uses both ACC and POW).
---Today the only such cards (Murder of Shriekers, Primal Totem, Revalis
---Penitent) lack both; no card has exactly one null. bridge.lua normalises those units to acc=0,
---pow="0/0", so unit.stats cannot tell; the printed card (CARD_DB,
---lua/cards.lua: stats.accuracy / stats.power_hit) can. Requires a `stats`
---table on the card: a fixture entry without one, or a unit not in CARD_DB,
---is not judged null. Used alone by the Counterattack/Riposte template
---(effects/templates.lua), where a RANGED defender retaliating at its rng is
---deliberate and Ranged Only must therefore not bite.
---@param unit_id string
---@return boolean
function Combat.has_melee_stats(unit_id)
    if not State.units[unit_id] then
        return false
    end
    return not (Combat.printed_stat_is_null(unit_id, "acc") or Combat.printed_stat_is_null(unit_id, "pow_hit"))
end

---Does this unit's PRINTED card carry ranged stats at all? A ranged attack
---uses RNG, ACC and POW, so a null in any of the three forbids it -- forever,
---not alterable (S53 CA-28, game_rules.md §5 + FAQ). Discordant Voice and
---Paxos Gorehorn print no RNG; Shriekers / Totem / Penitent print none of the
---three. Same printed-card rule as has_melee_stats (Combat.printed_stat_is_null).
---@param unit_id string
---@return boolean
function Combat.has_ranged_stats(unit_id)
    if not State.units[unit_id] then
        return false
    end
    return not (
        Combat.printed_stat_is_null(unit_id, "rng")
        or Combat.printed_stat_is_null(unit_id, "acc")
        or Combat.printed_stat_is_null(unit_id, "pow_hit")
    )
end

---Can this unit make ranged attacks at all (unit-only terms; no target, no
---range check)? The two gates, in order, and the one place their reasons
---live (validate_ranged_attack calls this):
---  1. "unit has no ranged stats" -- a printed-null RNG/ACC/POW: never, no
---     effect can change it;
---  2. "no ranged capability" -- effective RNG <= 0 now (a printed 0 an effect
---     could raise, e.g. Range from Hunter's Bow).
---On success also returns the effective rng, so the caller does not recompute it.
---@param unit_id string
---@return table {valid=bool, reason=string|nil, rng=number|nil}
function Combat.ranged_eligibility(unit_id)
    if not State.units[unit_id] then
        return { valid = false, reason = "unit not found" }
    end
    if not Combat.has_ranged_stats(unit_id) then
        return { valid = false, reason = "unit has no ranged stats" }
    end
    local eff_rng = Combat.effective_stat(unit_id, "rng")
    if eff_rng <= 0 then
        return { valid = false, reason = "no ranged capability" }
    end
    return { valid = true, rng = eff_rng }
end

---Can this unit make melee attacks at all (unit-only terms; no target, no
---range)? The null-stat term first, then Ranged Only -- the same reasons, in
---the same order, as validate_melee_attack (which calls this). Also gates a
---charge declaration (Movement.validate_charge, the Charge mode button, and
---through can_charge_any the Frenzied compulsion): a charge's step 5 is a
---melee attack, so a unit that cannot melee cannot declare one (S52 fix round).
---@param unit_id string
---@return table {valid=bool, reason=string|nil}
function Combat.melee_eligibility(unit_id)
    if not State.units[unit_id] then
        return { valid = false, reason = "unit not found" }
    end
    if not Combat.has_melee_stats(unit_id) then
        return { valid = false, reason = "unit has no melee stats" }
    end
    -- Ranged Only: cannot perform melee attacks
    if EffectRegistry and EffectRegistry.has_skill(unit_id, "Ranged Only") then
        return { valid = false, reason = "unit can only perform ranged attacks" }
    end
    return { valid = true }
end

---The ONE geometry clause of an attack (S54 CA-32, contract G22): could
---`attacker_id` physically deliver an `attack_type` attack onto `target_id`
---from where both stand right now? Range (Reach / effective RNG), then LoE
---(melee) or LoS with Pinpoint (ranged), then Obscuring unless Veilpiercer.
---
---Deliberately says NOTHING about ownership and nothing about the activation:
---`validate_melee_attack` / `validate_ranged_attack` add the enemy clause on
---top, while Shifting Winds' picker and resolver (R-S54-2) call this directly
---so a redirect onto the ATTACKER'S OWN unit -- the card's point -- stays
---legal while a redirect beyond RNG or behind a wall is never offered. The
---two sides cannot drift: there is one definition of "in range with LoS".
---
---Ranged runs `Combat.ranged_eligibility` first (a printed-null or 0 RNG can
---shoot nothing, with its own two reasons) unless the caller hands over the
---`eff_rng` it already computed via `opts.rng`. Refuses, never throws, on a
---missing unit. Reason strings are the validators' own -- callers and specs
---match on them.
---@param attacker_id string
---@param target_id string
---@param attack_type string "melee"|"ranged"
---@param opts table|nil { rng = number } -- precomputed effective RNG (ranged)
---@return table {valid=bool, reason=string|nil}
function Combat.validate_attack_geometry(attacker_id, target_id, attack_type, opts)
    -- A bot composes this label (review S54): anything but the two literals
    -- used to fall through to the RANGED branch and call a melee swing at 8"
    -- legal. Same rule as perform_attack's own S50 W9 refusal.
    if attack_type ~= "melee" and attack_type ~= "ranged" then
        return { valid = false, reason = "unknown attack type" }
    end
    local attacker = attacker_id and State.units[attacker_id]
    if not attacker then
        return { valid = false, reason = "attacker not found" }
    end
    local target = target_id and State.units[target_id]
    if not target then
        return { valid = false, reason = "target not found" }
    end
    -- The two full validators never needed this (same owner refuses first);
    -- an ownership-free caller does -- found by S54 when Shifting Winds offered
    -- the SHOOTER as its own redirect once it stood inside the 6" ring.
    if attacker_id == target_id then
        return { valid = false, reason = "cannot target itself" }
    end
    local exclude = { attacker.guid, target.guid }

    if attack_type == "melee" then
        -- Melee range: 1" by default, Reach's printed inches with Reach
        -- (S121, Combat.melee_reach: Reach 2 -> 2", Reach 3 -> 3").
        local melee_range = Combat.melee_reach(attacker_id)

        -- Distance check
        -- S121: distance half only; the LoE the July text adds to every
        -- measurement is the very next clause (its own refusal reason).
        if not Movement.is_within_distance(attacker_id, target_id, melee_range) then
            return { valid = false, reason = "target out of melee range" }
        end

        -- Melee requires LoE (not LoS) -- to ANY point of the target's base
        -- (S64, G32): the centre line first, else the target's rim.
        local loe =
            Movement.has_loe_to_base(attacker.position, target.position, Movement.base_radius_of(target), exclude)
        if not loe.clear then
            return { valid = false, reason = "no line of effect" }
        end

        return { valid = true }
    end

    -- Ranged. Effective range: the caller's, else Combat.ranged_eligibility's
    -- (which also refuses a unit that cannot shoot at all -- S53 G18).
    local eff_rng = opts and opts.rng
    if not eff_rng then
        local eligible = Combat.ranged_eligibility(attacker_id)
        if not eligible.valid then
            return eligible
        end
        eff_rng = eligible.rng
    end

    -- Range check
    -- S121: distance half only -- LoS (below) implies LoE: every LoE blocker
    -- (a tall region) also blocks LoS.
    if not Movement.is_within_distance(attacker_id, target_id, eff_rng) then
        return { valid = false, reason = "target out of range" }
    end

    -- Ranged requires LoS (Pinpoint: ignore unit blockers; S203: so does a
    -- Spotter of the attacker's side within 6" of an ENEMY target --
    -- Movement.los_opts_for, the one read the charge declaration shares)
    local los_opts = Movement.los_opts_for(attacker_id, target_id)
    -- To ANY point of the target's base (S64, G32), the Pinpoint opts on
    -- every sample ray.
    local los =
        Movement.has_los_to_base(attacker.position, target.position, Movement.base_radius_of(target), exclude, los_opts)
    if not los.clear then
        return { valid = false, reason = "no line of sight" }
    end

    -- Phase 2E: Veilpiercer (relic) bypasses Obscuring terrain.
    -- Veilpiercer is a relic name, not a skill (skills/relics are disjoint
    -- namespaces — same pattern as Reaper's Edge fix in 2H-32).
    if Terrain and Terrain.check_obscuring then
        local has_veilpiercer = false
        if attacker.attachments then
            for _, att in ipairs(attacker.attachments) do
                if att == "Veilpiercer" then
                    has_veilpiercer = true
                    break
                end
            end
        end
        -- S142 fix round (M1): the LoS trace's own arguments go along, so the
        -- target is seen only when ONE line is clear of units, tall terrain
        -- AND the mire (SKILL_DB "Obscuring": "Only units on this terrain can
        -- trace line of sight through it"; owner ruling 2026-11-16: "a line
        -- that crosses the mire does not count").
        if
            not has_veilpiercer
            and Terrain.check_obscuring(attacker_id, target_id, { exclude = exclude, opts = los_opts })
        then
            return { valid = false, reason = "obscured by terrain" }
        end
    end

    return { valid = true }
end

---Validate a melee attack.
---@param attacker_id string
---@param target_id string
---@return table {valid=bool, reason=string|nil}
function Combat.validate_melee_attack(attacker_id, target_id)
    local attacker = State.units[attacker_id]
    if not attacker then
        return { valid = false, reason = "attacker not found" }
    end
    local target = State.units[target_id]
    if not target then
        return { valid = false, reason = "target not found" }
    end

    -- Must be enemies
    if attacker.owner == target.owner then
        return { valid = false, reason = "cannot attack friendly unit" }
    end

    -- Null printed melee stats, then Ranged Only (Combat.melee_eligibility).
    -- Engagement.get_retaliators filters free hits through here.
    local eligible = Combat.melee_eligibility(attacker_id)
    if not eligible.valid then
        return eligible
    end

    -- Range (Reach) + LoE: the one geometry clause (S54, G22).
    return Combat.validate_attack_geometry(attacker_id, target_id, "melee")
end

---Validate a ranged attack.
---@param attacker_id string
---@param target_id string
---@return table {valid=bool, reason=string|nil}
function Combat.validate_ranged_attack(attacker_id, target_id)
    local attacker = State.units[attacker_id]
    if not attacker then
        return { valid = false, reason = "attacker not found" }
    end
    local target = State.units[target_id]
    if not target then
        return { valid = false, reason = "target not found" }
    end

    -- Must be enemies
    if attacker.owner == target.owner then
        return { valid = false, reason = "cannot attack friendly unit" }
    end

    -- Must have ranged capability (Combat.ranged_eligibility). Per
    -- game_rules.md §5 + FAQ: a printed-null RNG/ACC/POW (CARD_DB has no key;
    -- unit.stats holds the bridge's 0) can never ranged-attack and no effect
    -- can alter it -> "unit has no ranged stats". A printed RNG of 0 CAN be
    -- raised (the Range skill) -> "no ranged capability" only while the
    -- effective rng is still <= 0. effective_stat itself also returns 0 for a
    -- printed-null stat without firing on_compute_stat (S53 CA-29).
    local eligible = Combat.ranged_eligibility(attacker_id)
    if not eligible.valid then
        return eligible
    end

    -- Range (reusing the effective rng) + LoS/Pinpoint + Obscuring/Veilpiercer:
    -- the one geometry clause (S54, G22).
    return Combat.validate_attack_geometry(attacker_id, target_id, "ranged", { rng = eligible.rng })
end

---Does this attacker convert a natural 1 into a graze (S75, Clean Strike)?
---Read by `Combat.resolve_attack` only. Nil-safe for a spec that never loads
---the registry. The skill's DEFINITIONS entry lives in effects/templates.lua
---(`type = "clean_strike"`, which installs no handler -- this is the read).
---@param attacker_id string
---@return boolean
function Combat.has_clean_strike(attacker_id)
    if not (EffectRegistry and EffectRegistry.has_skill) then
        return false
    end
    return EffectRegistry.has_skill(attacker_id, "Clean Strike") and true or false
end

-- =========================================================
-- Attack resolution (classification only — it applies no damage, but it is
-- NOT free of side effects; see the docstring below)
-- =========================================================

---Resolve an attack roll: d20 + ACC vs DEF.
---POW modifiers (`pow_mod`, from skills/spells) apply once on normal
---hits/grazes and ONCE on crits: crit damage = pow_hit + pow_graze + pow_mod
---(ruling R-S52-5 -- a "+N POW" effect registers on `pow_mod`, never on both
---pows, or a crit gets +2N).
---Critical graze (nat 1) deals Config.CRIT_GRAZE_DAMAGE (1), no POW
---modifiers -- plus bonus_damage.
---
---NAMED BONUS DAMAGE (S53 CA-31 / RP-7): after the die is classified, ONE
---read of the virtual stat `bonus_damage` (base 0) is added to the damage of
---ALL FOUR results, crit_graze included (game_rules.md §6.3: "effects that
---say 'deal bonus damage' (Smite, Rites of Might) DO still apply" on a
---natural 1). The value is also returned as `result.bonus_damage`, so a site
---that later rebuilds `result.damage` from the pows (Disembody's hit->graze,
---Thunderous Devastation's upgrades) re-adds it UNCHANGED instead of
---re-reading the stat -- a one-shot handler has already spent itself by then.
---`result.bonus_damage` therefore reflects the PRE-conversion classification:
---`ctx.result_type` is set before the read, but no handler conditions on it
---today, and one that did would NOT be re-consulted after a conversion.
---
---SCOPE: `result.bonus_damage` is only this `on_compute_stat` channel (Rites of
---Might today). Smite's +5 is applied by its own resolver (effects/skills.lua)
---after classification, outside this channel; and Devastate / Rend (the
---templates.lua `effect = "bonus_damage"` definitions, which merely share the
---name) are added to the attack's damage at its damage site
---(Templates.attack_riders, S289), from the levels read here (`rider_levels`).
---
---🔴 THIS IS NOT A PURE FUNCTION, AND THE HEADER ABOVE USED TO SAY IT WAS.
---That sentence -- "Attack resolution (pure function — no side effects)" -- is
---the one that causes the mistake, because the signature is exactly the shape a
---bot's evaluator wants: hand it a hypothetical die and read the damage back.
---
---What it actually does: six `Combat.effective_stat` calls, each of which
---fires the `on_compute_stat` pipeline. Handlers on that pipeline may LATCH.
---`_resolvers["rites_of_might"]` (effects/spells.lua) is the live example --
---"the ally's next attack deals extra damage" is implemented as a one-shot that
---spends itself on the `bonus_damage` READ (until S53 it rode the first
---`pow_hit`/`pow_graze` read). MEASURED before S35:
---baseline damage 4; a speculative preview returned 5 AND consumed the buff;
---the attack the caster then actually made dealt 4. Three echo, spent on a
---hypothesis, with nothing printed.
---
---🔴 SPECULATIVE CALLERS MUST PASS `{ preview = true }` (or call
---`Combat.preview_attack`, which is the same thing under a name that says so).
---The flag rides `ctx.preview` into every `on_compute_stat` payload's
---`context`, and a latching handler MUST honour it: apply the modifier, do not
---spend the latch. A preview and a real resolve therefore return identical
---numbers -- the point is what is left standing afterwards, not what is read.
---Any future consume-on-read handler has to check the same flag; there is one
---such handler in the engine today (Rites of Might) and it does.
---
---WHAT IS SAFE TO CALL SPECULATIVELY, for Stage 3's evaluator:
--- * `Combat.preview_attack` / `resolve_attack(..., { preview = true })` -- yes.
--- * `Combat.validate_melee_attack` / `validate_ranged_attack` -- yes, pure.
--- * `Combat.effective_stat` -- read-only for every handler in the engine
---   EXCEPT a live one-shot, so route damage reads through `preview_attack`
---   rather than reading `bonus_damage` directly when a buff may be up.
--- * `Combat.apply_damage`, `check_defeat`, `process_defeat`, `roll_die` -- NO.
---   Those mutate, prompt, or both.
---@param attacker_id string
---@param target_id string
---@param attack_type string "melee"|"ranged"
---@param die_value number The d20 roll result (1-20)
---@param opts table|nil { preview = true } to evaluate without spending
---       one-shot buffs. Omitted (the default) = a real attack, byte-identical
---       to every pre-S35 call site.
---@return table {die_value, acc, total, def, result_type, damage, is_critical, bonus_damage}
function Combat.resolve_attack(attacker_id, target_id, attack_type, die_value, opts)
    local ctx = {
        attack_type = attack_type,
        attacker_id = attacker_id,
        defender_id = target_id,
        preview = (opts and opts.preview) or nil,
        -- S77 F1: a retaliation / free hit (Combat.resolve_retaliation).
        retaliation = (opts and opts.retaliation == true) or nil,
    }
    local acc = Combat.effective_stat(attacker_id, "acc", ctx)
    -- S160 (T2): Brewing Fate's ACC change from an `after_attack_roll` window
    -- opened outside perform_attack (Actions.after_attack_roll_then); added
    -- last, as perform_attack's priority-50 on_compute_stat handler adds it.
    if opts and tonumber(opts.acc_bonus) then
        acc = acc + tonumber(opts.acc_bonus)
    end
    local def = Combat.effective_stat(target_id, "def", ctx)
    local pow_hit = Combat.effective_stat(attacker_id, "pow_hit", ctx)
    local pow_graze = Combat.effective_stat(attacker_id, "pow_graze", ctx)
    local pow_mod = Combat.effective_stat(attacker_id, "pow_mod", ctx)
    local total = die_value + acc

    local result_type, damage, is_critical

    if die_value == 20 then
        result_type = "crit_hit"
        damage = pow_hit + pow_graze + pow_mod -- modifier applied ONCE
        is_critical = true
    elseif die_value == 1 and Combat.has_clean_strike(attacker_id) then
        -- S75: Clean Strike (Myrkosian Magnifier) -- "Whenever this unit scores
        -- a critical graze, it becomes a graze instead." Converted HERE, at
        -- classification, so every attack the bearer makes (its own, a
        -- retaliation / free hit, a skill attack) and every preview read the
        -- same result. A NORMAL graze: POW and its modifiers apply, and it is
        -- never upgraded to a hit even when 1 + ACC meets DEF.
        result_type = "graze"
        damage = pow_graze + pow_mod
        is_critical = false
    elseif die_value == 1 then
        result_type = "crit_graze"
        damage = Config.CRIT_GRAZE_DAMAGE -- no pow_mod
        is_critical = true
    elseif total >= def then
        result_type = "hit"
        damage = pow_hit + pow_mod
        is_critical = false
    else
        result_type = "graze"
        damage = pow_graze + pow_mod
        is_critical = false
    end

    -- S53 CA-31 / RP-7: named bonus damage ("deals X extra damage" -- Rites of
    -- Might) is read ONCE, AFTER classification, and lands on every result,
    -- the natural 1 included (game_rules.md §6.3: a natural 1 takes no POW
    -- modifiers, but "bonus damage" effects still apply). ctx.result_type is
    -- set first; note a recalc site re-adds this value unchanged after a
    -- conversion, so a handler conditioning on it sees the ORIGINAL class.
    ctx.result_type = result_type
    local bonus_damage = Combat.effective_stat(attacker_id, "bonus_damage", ctx)
    damage = damage + bonus_damage

    local scored = {
        die_value = die_value,
        acc = acc,
        total = total,
        def = def,
        result_type = result_type,
        damage = damage,
        is_critical = is_critical,
        bonus_damage = bonus_damage,
    }
    -- S289 fix round: the attacker's Devastate / Rend levels, read here with the attack's other numbers and carried
    -- in the result, so an attacker removed (not defeated) in its hit window still deals them
    -- (Templates.attack_riders). Only when it has one: other results keep their shape.
    local rider_levels = Combat.rider_levels(attacker_id)
    if rider_levels then
        scored.rider_levels = rider_levels
    end
    -- S193 (item 6.13): every real attack's roll is a game-log line (a skill
    -- attack, a retaliation and a spell's attack fire no on_attack_result);
    -- a preview never is.
    if not ctx.preview and GameLog and GameLog.attack then
        pcall(GameLog.attack, attacker_id, target_id, attack_type, scored, opts)
    end
    return scored
end

---S289 fix round: `unit_id`'s Devastate and Rend levels now, { Devastate = n, Rend = n }, or nil when it has
---neither (or the skill registry is not loaded).
---@param unit_id string
---@return table|nil
function Combat.rider_levels(unit_id)
    if not (EffectRegistry and EffectRegistry.has_skill) then
        return nil
    end
    local dv = tonumber(EffectRegistry.has_skill(unit_id, "Devastate")) or 0
    local rd = tonumber(EffectRegistry.has_skill(unit_id, "Rend")) or 0
    if dv <= 0 and rd <= 0 then
        return nil
    end
    return { Devastate = dv, Rend = rd }
end

---Evaluate an attack WITHOUT spending anything — the entry point a bot's
---search, a "what would this do?" HUD readout, or any speculative caller
---should reach for instead of `Combat.resolve_attack`.
---
---Identical numbers to `resolve_attack` with the same arguments; the only
---difference is that one-shot `on_compute_stat` buffs (Rites of Might) report
---their contribution and stay up. Call it as many times as you like.
---
---It is still not a *pure* function in the strict sense -- it fires the
---`on_compute_stat` pipeline, so a badly-behaved future handler could mutate
---through it -- but every handler in the engine today either only reads or
---honours `context.preview`.
---@param attacker_id string
---@param target_id string
---@param attack_type string "melee"|"ranged"
---@param die_value number The d20 roll result (1-20)
---@return table {die_value, acc, total, def, result_type, damage, is_critical, bonus_damage}
function Combat.preview_attack(attacker_id, target_id, attack_type, die_value)
    return Combat.resolve_attack(attacker_id, target_id, attack_type, die_value, { preview = true })
end

---S292 fix round (A30): see Combat.add_roll_facts.
local _resolve_attack_for_facts = Combat.resolve_attack

-- =========================================================
-- S75 F2: on_attack_outcome -- ONE narrow event at EVERY attack resolution
-- =========================================================
-- Payload: { attacker_id, target_id, attack_type, result, result_type,
-- distracted, retaliation }. Fired:
--   * by every on_attack_resolved emitter, MERGED into that same ordered fire
--     (Events.fire_ordered's `opts.also = Combat.OUTCOME_ALSO`), so a handler
--     that queues onto `continuations` (Repelled) is ordered by section 14.4
--     against the attack's other triggers -- the payload IS the
--     on_attack_resolved payload, stamped by Combat.stamp_attack_outcome;
--   * by Combat.resolve_retaliation beside on_retaliation_resolved
--     (retaliation = true, both kinds);
--   * by the four paths that fire neither attack event -- Trial of Stone
--     (both swings), Rebounding Throw, the Divine Retribution free attack,
--     Tempest Scepter's path attacks -- through Combat.fire_attack_outcome
--     (a plain fire, no continuations: a listener acts inline).
-- Those four deliberately do NOT fire on_attack_resolved: converting an
-- emitter turns every listener on (Cleave, Hit and Run, Counterattack ...).
-- NEVER fired by Combat.resolve_attack itself, so a preview never fires it.
-- `distracted` is `result.distracted`, which Distract sets in the damage
-- pipeline (templates.lua) when it turns the hit into a critical graze;
-- `result_type` is left as scored. Listeners: Mockery, Repelled.

Combat.OUTCOME_ALSO = { "on_attack_outcome" }

---Stamp the on_attack_outcome fields onto an on_attack_resolved payload
---(it already carries attacker_id / target_id / attack_type / result).
---Call it right before the ordered fire, after damage (Distract has run).
---@param ev table
---@return table ev
function Combat.stamp_attack_outcome(ev)
    local result = ev.result
    ev.result_type = (type(result) == "table" and result.result_type) or nil
    ev.distracted = type(result) == "table" and result.distracted == true
    ev.retaliation = ev.retaliation == true
    return ev
end

---Fire on_attack_outcome as a plain event for an attack resolution that has
---no on_attack_resolved fire of its own (a retaliation, the four paths above).
---@param attacker_id string
---@param target_id string
---@param attack_type string "melee"|"ranged"
---@param result table|nil the resolve_attack result
---@param retaliation boolean|nil
function Combat.fire_attack_outcome(attacker_id, target_id, attack_type, result, retaliation)
    if type(result) ~= "table" then
        return
    end
    Events.fire(
        "on_attack_outcome",
        Combat.stamp_attack_outcome({
            attacker_id = attacker_id,
            target_id = target_id,
            attack_type = attack_type,
            result = result,
            retaliation = retaliation == true,
        })
    )
end

-- =========================================================
-- S207 (Nar'Tak stage 10): the damage an attack DEALT
-- =========================================================
-- Stone's Dominance counts what one attack dealt, after reductions and
-- preventions, an absorb and overkill included: the figure Combat.apply_damage
-- already tallies for Trial of Stone (`context.tally`, July 2026 FAQ p24). It is
-- added up on the attack's result table, per unit the attack was aimed at (an
-- absorber's share is booked to the unit it absorbed for), from every apply that
-- names the attack: `context.source_context.attack` (every attack path's own
-- damage, Devastate / Rend included since S289: Templates.attack_riders), or
-- `context.dealt_for` where the apply carries no attack context (each Trial of
-- Stone swing). A separate effect (a splash, Death Throes, a second attack) names
-- no attack and is not counted.

---Book `n` damage an apply landed (or absorbed) to the attack it names, if any.
---@param context table|nil the apply_damage context
---@param target_id string|nil the unit the apply hit
---@param n number|nil
function Combat.note_attack_dealt(context, target_id, n)
    if type(context) ~= "table" then
        return
    end
    local sc = type(context.source_context) == "table" and context.source_context or nil
    local atk = context.dealt_for
    if type(atk) ~= "table" then
        atk = sc and sc.attack
    end
    if type(atk) ~= "table" then
        return
    end
    local key = (sc and sc.absorbed_for) or target_id
    if key == nil then
        return
    end
    atk.dealt_to = type(atk.dealt_to) == "table" and atk.dealt_to or {}
    atk.dealt_to[key] = (atk.dealt_to[key] or 0) + math.max(0, tonumber(n) or 0)
    -- the activation the attack was made in (false: none), stamped when its
    -- damage is first booked: a retaliation drained before the attack's outcome
    -- is read can kill the attacker and end that activation (review fix F1)
    if atk.activation == nil then
        atk.activation = State.current_activation or false
    end
    -- the dealing unit's seat and card, read while it is on the table (it may be
    -- gone by the time the attack's outcome is read: a retaliation, its own Recoil)
    local src = context.source_unit_id or context.dealt_by
    local u = src and State.units[src]
    if atk.dealt_by_owner == nil and u then
        atk.dealt_by_owner = u.owner
        atk.dealt_by_true_owner = u._entrapped_true_owner
        atk.dealt_by_card = u.card_name
    end
end

---The damage one attack dealt: the highest amount booked to a single unit it was
---aimed at (an attack aimed at one unit: that unit's figure). 0 for none.
---@param result table|nil the attack's resolve_attack result
---@return number
function Combat.attack_dealt(result)
    local best = 0
    local d = type(result) == "table" and result.dealt_to or nil
    for _, n in pairs(type(d) == "table" and d or {}) do
        if type(n) == "number" and n > best then
            best = n
        end
    end
    return best
end

-- =========================================================
-- Dice
-- =========================================================

---Roll a d20 for the given player. Theatrical: in production the engine
---raises a `die_roll` pending decision and the UI waits for the player
---to physically roll the die. Deterministic tests set Combat._die_override
---to skip the prompt entirely. Callers may pass a `context` table to
---surface a reason ("attack" / "retaliation" / skill/spell name, plus
---optional attacker_card / target_card) in the prompt.
---@param player_key string "player1"|"player2"
---@param callback function Called with (die_value)
---@param context table|nil {reason, attacker_card, target_card, ...}
function Combat.roll_die(player_key, callback, context)
    -- Test override: skip the prompt entirely.
    if Combat._die_override then
        local val = Combat._die_override
        if not Combat._die_override_persist then
            Combat._die_override = nil
        end
        if rawget(_G, "Cues") and Cues.die_value then
            pcall(Cues.die_value, player_key, val)
        end -- S264
        callback(val)
        return
    end

    -- 2026-08-04 sweep Item 2: some callers (e.g. Tempest Scepter's
    -- path_drain, effects/legacies.lua:~1572) are blocked inside a
    -- continuation reachable ONLY from `callback` above, and need to
    -- advance their own drain instead of stalling when this decision can't
    -- be rendered. Thread an optional per-call-site context.on_refused onto
    -- the decision so state.lua's shared refusal mechanism reaches them.
    -- Nothing changes for the many callers that don't set it.
    --
    -- S76 F2 (ruling PN-8): a die that is never rolled ends the attack it
    -- belonged to, so a Penance amount held for it is dropped here, before the
    -- site's own refusal terminal. Wrapped only when the site HAS an
    -- on_refused: its absence is load-bearing for state.lua's refusal
    -- semantics, and such a latch still dies at the next offer's clear. The
    -- wrapper replaces context.on_refused too: the decision and its context
    -- keep naming ONE escape hatch (s34's identity pin).
    local site_refused = context and context.on_refused
    local on_refused = nil
    if site_refused then
        on_refused = function(...)
            Combat.clear_penance_for_seat(player_key)
            return site_refused(...)
        end
        context.on_refused = on_refused
    end
    State.set_pending_decision({
        type = "die_roll",
        player_key = player_key,
        context = context or {},
        callback = callback,
        on_refused = on_refused,
    })
end

-- =========================================================
-- S76: Penance (Expiatrine Scourge) -- the pre-roll offer
-- =========================================================
-- "Whenever this unit performs an attack, you may deal up to 2 damage to it.
-- If you do, that attack deals that much extra damage." Delegated rulings
-- PN-1..PN-7 (spec/s76_q2_spec.lua header). The offer runs immediately BEFORE
-- the attack's d20 at every attack site the bearer performs (its own attack,
-- _resolve_free_attack, the granted-AP attack, Fang's free attack, a
-- retaliation / free hit; and since the S76 fixer, every skill attack in
-- effects/skills.lua, Trial of Stone's two swings and Rebounding Throw in
-- effects/spells.lua, Divine Retribution and each Tempest Scepter path attack
-- in effects/legacies.lua -- spec/s76_fm_spec.lua). The extra (PN-2': the
-- amount chosen, once any of it was suffered) is held here, bound to the
-- defender, and the Penance effect (templates.lua `penance`) reads it into the
-- attack's ONE `bonus_damage` read.
--
-- Module state, deliberately NOT serialized: the latch lives between the
-- answer and the roll, and a reload there loses the die_roll too (Flow class
-- B). Combat.reset clears it; so do the start of every offer and a refused
-- attack die (Combat.roll_die, ruling PN-8).

---@type table<string, {amount: integer, target_id: string}>
Combat._penance = {}

---The extra damage held for `unit_id`'s attack, or nil. With `target_id`, only
---when the held amount is bound to that defender.
---@param unit_id string
---@param target_id string|nil
---@return integer|nil
function Combat.penance_pending(unit_id, target_id)
    local p = Combat._penance[unit_id]
    if not p then
        return nil
    end
    if target_id ~= nil and p.target_id ~= target_id then
        return nil
    end
    return p.amount
end

---Drop `unit_id`'s held Penance amount.
---@param unit_id string
function Combat.clear_penance(unit_id)
    Combat._penance[unit_id] = nil
end

---Drop every held Penance amount of a unit `player_key` owns (S76 F2, PN-8: a
---refused attack die). Between an answer and its roll only ONE attack is in
---flight, so the seat that would have rolled names it.
---@param player_key string|nil
function Combat.clear_penance_for_seat(player_key)
    for uid in pairs(Combat._penance) do
        local u = State.units[uid]
        if u == nil or u.owner == player_key then
            Combat._penance[uid] = nil
        end
    end
end

---S76 F2 (drift): the ONE nil-safe wrapper every effects file uses around
---Combat.offer_penance (it replaced three identical file-local copies in
---skills.lua, spells.lua and legacies.lua). `proceed()` once when the attack
---goes on, `on_self_defeated()` once when the attacker's own Penance defeated
---it.
---@param attacker_id string
---@param target_id string
---@param attack_type string
---@param proceed fun()
---@param on_self_defeated fun()|nil
---@param settle table|nil
function Combat.penance_then(attacker_id, target_id, attack_type, proceed, on_self_defeated, settle)
    if Combat.offer_penance then
        Combat.offer_penance(attacker_id, target_id, attack_type, proceed, on_self_defeated, settle)
        return
    end
    proceed()
end

---Parse a penance answer into an amount: { card_name = "2" } (the card-pick
---slot click), { amount = 2 }, or a number. Anything else is 0 (a decline).
---@param choice any
---@return integer
local function _penance_amount(choice)
    local raw = choice
    if type(choice) == "table" then
        raw = choice.amount
        if raw == nil then
            raw = choice.card_name
        end
    end
    local n = tonumber(raw)
    if not n or n ~= n then
        return 0
    end
    return math.floor(n)
end

---The Penance offer for an attack `attacker_id` is about to roll against
---`target_id`. Calls `proceed()` exactly once when the attack goes on (nothing
---offered, declined, or paid and survived), or `on_bearer_defeated()` exactly
---once when the bearer's own Penance defeated it -- then the attack does not
---happen (no die, no damage, no outcome event). Never throws.
---
---  * No Penance, the bearer or the defender gone, or 0 health -> proceed().
---  * S92 (M5-ctl-3): a bot seat is asked like any seat (PN-5 superseded).
---  * The offer: 0 .. min(level, health), decision `penance` at the bearer
---    owner's seat. An unrenderable prompt declines.
---  * Paid: the SYNC apply_damage (the Fang precedent -- normal mitigation,
---    no absorb / Persist / swift window). PN-2' (S76 F2, overturning PN-2):
---    the extra damage is the amount CHOSEN, provided the bearer suffered at
---    least 1 of it ("if you do": mitigated to 0 is not doing it -> +0). It
---    is held for this defender. A lethal result is processed as a defeat
---    with no killer, and the attack is cancelled only when the bearer is
---    actually gone (or not above 0 health) once that defeat has resolved.
---  * `settle` (plain data, optional) rides the decision context so a reload
---    at this prompt settles exactly like the die_roll it precedes (Flow
---    `_settle_attack_roll`; S76 F2, PN-7').
---@param attacker_id string
---@param target_id string
---@param attack_type string "melee"|"ranged"
---@param proceed fun()
---@param on_bearer_defeated fun()|nil
---@param settle table|nil { perform_attack, free, reason, attacker_id, attacker_card }
function Combat.offer_penance(attacker_id, target_id, attack_type, proceed, on_bearer_defeated, settle)
    -- A held amount from an attack that never rolled (cancelled after the
    -- answer) must not ride into this one.
    Combat.clear_penance(attacker_id)

    local ran = false
    local function go()
        if ran then
            return
        end
        ran = true
        proceed()
    end
    local function dead()
        if ran then
            return
        end
        ran = true
        if on_bearer_defeated then
            on_bearer_defeated()
        end
    end

    local unit = State.units[attacker_id]
    local level = unit
        and State.units[target_id]
        and EffectRegistry
        and EffectRegistry.has_skill
        and EffectRegistry.has_skill(attacker_id, "Penance")
    if not level then
        go()
        return
    end
    local cap = math.min(tonumber(level) or 0, unit.health or 0)
    if cap <= 0 then
        go()
        return
    end
    -- M5-ctl-3 (S92): a bot seat IS asked now -- Bot.tick answers the prompt
    -- through the normal pending decision (Bot.SPECIFIC.penance).
    -- M5-ctl-10: an undriven bot seat declines, as before S92.
    if State.bot_undriven and State.bot_undriven(unit.owner) then
        go()
        return
    end

    local options = {}
    for n = 1, cap do
        options[#options + 1] = tostring(n)
    end
    local target = State.units[target_id]
    local answered = false

    local function pay(amount)
        local cur = State.units[attacker_id]
        if not cur then
            dead()
            return
        end
        amount = math.min(amount, cap, cur.health or 0)
        if amount <= 0 then
            go()
            return
        end
        State.clear_undo()
        local before = cur.health or 0
        Combat.apply_damage(attacker_id, amount, {
            source = "skill",
            source_unit_id = attacker_id,
            source_context = { skill = "Penance" },
        })
        local after_unit = State.units[attacker_id]
        local suffered = before - ((after_unit and after_unit.health) or 0)
        -- PN-2': "if you do" -- the extra is the amount CHOSEN, once any of it
        -- was actually suffered (mitigated to 0 -> +0).
        local extra = (suffered > 0) and amount or 0
        if printToAll then
            printToAll(
                string.format(
                    "Penance: %s suffers %d -- its attack on %s deals %d extra damage",
                    tostring(unit.card_name or attacker_id),
                    suffered,
                    tostring((target and target.card_name) or target_id),
                    extra
                ),
                { r = 1, g = 0.6, b = 0.6 }
            )
        end
        if not after_unit then
            dead()
            return
        end
        local function hold_and_go()
            if extra > 0 then
                Combat._penance[attacker_id] = { amount = extra, target_id = target_id }
            end
            go()
        end
        if Combat.check_defeat(attacker_id) then
            -- Killer nil: a self-kill credits nobody (the Fang precedent).
            -- A throw inside the defeat still reaches the attack's terminal
            -- (`dead` is one-shot), so the flow that raised the attack never
            -- strands. No force-removal here: the S45 teardown fence owns
            -- every `State.units[x] = nil` site.
            --
            -- S76 F2: decided on the bearer's state AFTER the defeat resolved,
            -- not on the lethal hit -- a defeat something saved leaves the
            -- bearer standing, and its attack goes on with the extra it paid.
            local ok = pcall(Combat.process_defeat, attacker_id, nil, function()
                local still = State.units[attacker_id]
                if still and (still.health or 0) > 0 and not still._defeating then
                    hold_and_go()
                else
                    dead()
                end
            end)
            if not ok then
                dead()
            end
            return
        end
        hold_and_go()
    end

    State.set_pending_decision({
        type = "penance",
        player_key = unit.owner,
        unit_id = attacker_id,
        context = {
            unit_id = attacker_id,
            card_name = unit.card_name,
            target_id = target_id,
            target_card = target and target.card_name,
            attack_type = attack_type,
            max = cap,
            options = options,
            -- S76 F2 (PN-7'): the die_roll's own settle fields, so a reload
            -- at this prompt refunds exactly as a reload at the die does.
            perform_attack = settle and settle.perform_attack or nil,
            free = settle and settle.free or nil,
            reason = settle and settle.reason or nil,
            attacker_id = settle and settle.attacker_id or nil,
            attacker_card = settle and settle.attacker_card or nil,
        },
        callback = function(choice)
            if answered then
                return
            end
            answered = true
            pay(_penance_amount(choice))
        end,
        -- The prompt could not be shown: decline (the "may"), the attack goes on.
        on_refused = function()
            if answered then
                return
            end
            answered = true
            go()
        end,
    })
end

-- Registry of dice the engine is currently waiting on. Keyed by
-- player_key → one-shot callback(value). Consumed by onObjectRandomize
-- (Phase 2H-46: keyed by player rather than GUID so the player can roll
-- ANY of their tinted d20s — previously TTS clone-GUID drift could land
-- a randomize on a non-cached die and the prompt would freeze).
Combat._roll_waiters = Combat._roll_waiters or {}

---Await a physical die roll by the player. Registers a one-shot waiter
---keyed by player_key. Fires when ANY d20 of the player's tint is
---randomized (right-click → Randomize). Honors Combat._die_override
---for tests.
---@param player_key string "player1" or "player2"
---@param callback function(value:number)
function Combat.await_player_roll(player_key, callback)
    if Combat._die_override then
        local val = Combat._die_override
        if not Combat._die_override_persist then
            Combat._die_override = nil
        end
        callback(val)
        return
    end

    local resolved = false
    Combat._roll_waiters[player_key] = function(value)
        if resolved then
            return
        end
        resolved = true
        Combat._roll_waiters[player_key] = nil
        callback(value)
    end

    -- S99: the seat is about to look for its d20. Bridge.get_player_die puts a
    -- fresh unlocked one on the seat's spot when none of its tint is on the
    -- table (S96's heal) -- until now it ran only for a bot seat
    -- (Bot.roll_physical), so a human whose die had vanished was asked to roll
    -- with nothing to roll. Asked AFTER the waiter is registered, and guarded: a
    -- lookup that throws must not cost the roll.
    if Bridge and Bridge.get_player_die then
        pcall(Bridge.get_player_die, player_key)
    end
end

---Resolve a TTS die object's owner by tint. Returns "player1" for red,
---"player2" for blue, nil otherwise. Mirrors the tint check in
---Bridge.get_player_die.
---@param die_obj userdata
---@return string|nil
local function _die_owner_by_tint(die_obj)
    local ok_n, name = pcall(function()
        return die_obj.name
    end)
    if not ok_n or name ~= "Die_20" then
        return nil
    end
    local ok_t, t = pcall(function()
        return die_obj.getColorTint()
    end)
    if not ok_t or type(t) ~= "table" then
        return nil
    end
    local r, g, b = t.r or 0, t.g or 0, t.b or 0
    if r > 0.5 and g < 0.3 and b < 0.3 then
        return "player1"
    elseif b > 0.5 and r < 0.3 then
        return "player2"
    end
    return nil
end

---S193 (online fix 1.1): may `player_color` roll the die of seat `owner`?
---Online only (State.hot_seat == false). Falls open on a nil colour (a
---scripted roll, Bot.roll_physical), on an owner with no colour, and on an
---owner whose colour nobody occupies (a bot seat, a disconnect), so neither
---a bot nor a dropped player can freeze the roll.
---
---Review R-D2: this IS Bridge.seat_ok (the one shared seat predicate, whose
---five arms are exactly the above); only a partial load without Bridge falls
---open here.
---@param owner string "player1"|"player2"
---@param player_color string|nil
---@return boolean ok, string|nil owner_color
function Combat._die_roller_ok(owner, player_color)
    if not (Bridge and Bridge.seat_ok) then
        return true
    end
    return Bridge.seat_ok(player_color, owner)
end

---Review R-S2: a settle generation per seat. An armed settle (the owner's
---roll, waiting for the die to rest) captures the generation; bumping it
---cancels that settle, so a value the OTHER seat put on the die (a pickup, a
---typed number, its own re-roll) is never read as the owner's roll. The
---waiter stays armed: the owner rolls again.
---@type table<string, integer>
Combat._settle_gen = Combat._settle_gen or {}
---Seats with a settle in flight (armed, die not yet at rest).
---@type table<string, boolean>
Combat._settle_live = Combat._settle_live or {}

---R-S2: an engine d20 the other seat is touching. Returns the die's seat and
---the owner's colour when `player_color` may NOT touch it now (Bridge.seat_ok
---via _die_roller_ok: hot seat, a nil colour and an unseated owner fall open);
---nil for anything else.
---@param die_obj userdata|nil
---@param player_color string|nil
---@return string|nil owner, string|nil owner_color
local function _foreign_die_touch(die_obj, player_color)
    if not die_obj or player_color == nil then
        return nil
    end
    local owner = _die_owner_by_tint(die_obj)
    if not owner then
        return nil
    end
    local ok, owner_color = Combat._die_roller_ok(owner, player_color)
    if ok then
        return nil
    end
    return owner, owner_color
end

---R-S2: cancel `owner`'s in-flight settle (if any) and tell the owner to roll
---again. Never throws.
---@param owner string
---@param toucher string the colour that touched the die
local function _cancel_settle(owner, toucher)
    local was_live = Combat._settle_live[owner] == true
    Combat._settle_gen[owner] = (Combat._settle_gen[owner] or 0) + 1
    Combat._settle_live[owner] = nil
    if was_live and Bridge and Bridge.tell then
        pcall(
            Bridge.tell,
            owner,
            tostring(toucher) .. " touched your d20 while it was rolling — roll it again.",
            { r = 1, g = 0.7, b = 0.4 }
        )
    end
end

---R-S2: tell the toucher whose die it is. Never throws.
local function _tell_not_your_die(player_color, owner_color)
    if Bridge and Bridge.tell then
        pcall(
            Bridge.tell,
            player_color,
            "That d20 is " .. tostring(owner_color) .. "'s: only " .. tostring(owner_color) .. " can roll it.",
            { r = 1, g = 0.7, b = 0.4 }
        )
    end
end

---R-S2: onObjectPickUp of an engine d20. Online, the other seat picking up a
---die whose owner's roll is awaited cancels any settle in flight (the owner
---rolls again) and is told whose die it is. Nothing happens when no roll is
---awaited. True when the pickup was a foreign touch of an awaited die.
---@param die_obj userdata
---@param player_color string|nil
---@return boolean
function Combat._on_die_picked_up(die_obj, player_color)
    local owner, owner_color = _foreign_die_touch(die_obj, player_color)
    if not owner or not (Combat._roll_waiters and Combat._roll_waiters[owner]) then
        return false
    end
    _cancel_settle(owner, player_color)
    _tell_not_your_die(player_color, owner_color)
    return true
end

---R-S2: onObjectNumberTyped on an engine d20. Online, a number typed by the
---other seat is refused (the caller returns true so TTS does not set the
---face), with any settle in flight cancelled. True when refused.
---@param die_obj userdata
---@param player_color string|nil
---@return boolean refused
function Combat._on_die_number_typed(die_obj, player_color)
    local owner, owner_color = _foreign_die_touch(die_obj, player_color)
    if not owner then
        return false
    end
    if Combat._roll_waiters and Combat._roll_waiters[owner] then
        _cancel_settle(owner, player_color)
    end
    _tell_not_your_die(player_color, owner_color)
    return true
end

---Handle a die settling after a randomize. Called by onObjectRandomize
---in main.lua. Matches the die to the player by tint (Phase 2H-46:
---previously matched by GUID — TTS clone-GUID drift could leave the
---engine waiting forever).
---
---S193 (online fix 1.1): `player_color` is the colour that rolled or dropped
---the die. Online, a roll by a colour other than the die owner's seated
---colour is refused: the waiter stays armed and the roller is told privately.
---Optional, so a caller that passes no colour keeps the old behaviour.
---@param die_obj userdata
---@param player_color string|nil
function Combat._on_die_settled(die_obj, player_color)
    if not die_obj or type(die_obj.getGUID) ~= "function" then
        return
    end
    local owner = _die_owner_by_tint(die_obj)
    if not owner then
        return
    end
    local waiter = Combat._roll_waiters and Combat._roll_waiters[owner]
    if not waiter then
        return
    end
    local roller_ok, owner_color = Combat._die_roller_ok(owner, player_color)
    if not roller_ok then
        -- Review R-S2: the other seat's roll also re-tumbles the die under
        -- an owner's settle that is still in flight -- cancel it, or that
        -- settle would read the other seat's roll as the owner's.
        if Combat._settle_live[owner] then
            _cancel_settle(owner, player_color)
        end
        _tell_not_your_die(player_color, owner_color)
        return
    end
    -- R-S2: this settle's generation; a foreign touch before the die rests
    -- bumps it and the read below is skipped.
    local gen = Combat._settle_gen[owner] or 0
    Combat._settle_live[owner] = true
    local function cancelled()
        return (Combat._settle_gen[owner] or 0) ~= gen
    end
    -- Defer value read until the die is fully at rest. Wait.condition
    -- polls; if already resting, toRunFunc fires next frame.
    --
    -- S46 F8: the poll reads the HANDLE every frame, and the new-game teardown
    -- destroys the battlefield dice (they are start_standard clones). A method
    -- or field read on a destroyed object from a later frame throws a CLR
    -- NullReferenceException that bypasses pcall (measured 2026-09-26, m1),
    -- while `isDestroyed()` is safe on it and answers true at once (m1, m3).
    -- So every read is gated on `isDestroyed()`, and a vanished die ends the
    -- poll without calling the waiter. A handle without the method (a spec
    -- fake) reads as alive, i.e. the old behaviour.
    local function gone()
        local ok, dead = pcall(function()
            return die_obj.isDestroyed()
        end)
        return ok and dead == true
    end
    Wait.condition(function()
        if cancelled() then
            return
        end
        Combat._settle_live[owner] = nil
        if gone() then
            return
        end
        if Combat._roll_waiters and Combat._roll_waiters[owner] then
            local value = die_obj.getValue()
            -- S244: a lesson's step forces this roll's result (the die is turned to it).
            local lesson = rawget(_G, "Lesson")
            if lesson and lesson.on and lesson.die_result then
                -- A throw in a step's code must not hang the roll: one line,
                -- and the die's own value stands.
                local ok_l, v_l = pcall(lesson.die_result, owner, value, die_obj)
                if ok_l and v_l ~= nil then
                    value = v_l
                elseif not ok_l then
                    printToAll("[Lesson] a step failed on a roll: " .. tostring(v_l), { r = 1, g = 0.6, b = 0.3 })
                end
            end
            waiter(value)
        end
    end, function()
        if cancelled() or gone() then
            return true
        end
        return die_obj.resting
    end)
end

-- =========================================================
-- Damage application
-- =========================================================

---S198 (Nar'Tak stage 1): is damage from `source_unit_id` to `target_id` RELENTLESS ("Damage dealt by
---this unit cannot be prevented, absorbed, or reduced")? True when the source unit holds the skill
---(printed, or granted by Anga-Kith Fangs: EffectRegistry.has_skill sees both). A unit's damage to
---ITSELF is not (Penance: a cost it pays is not damage it deals). Builder's ruling, docs/decisions.md.
---@param source_unit_id string|nil
---@param target_id string|nil
---@return boolean
function Combat.is_relentless(source_unit_id, target_id)
    if type(source_unit_id) ~= "string" or source_unit_id == target_id then
        return false
    end
    if not (EffectRegistry and EffectRegistry.has_skill) then
        return false
    end
    return EffectRegistry.has_skill(source_unit_id, "Relentless") and true or false
end

---S276 (owner ruling 2026-12-21, Rush of Salvation against Phasing): does `target_id`'s Phasing prevent this
---attack's damage? Phasing: "Whenever a graze is scored against this unit, it prevents the damage." True for a
---plain graze (`source_context.attack_result == "graze"`, the field the Phasing handler reads; a critical graze is
---not prevented, owner 2026-12-19) against a unit holding Phasing, unless the dealer is Relentless. Prevented
---damage is not damage "that would be dealt", so a Rush of Salvation absorber takes none of it: the absorb sites
---hand such damage to the defender, whose own Phasing prevents it (and says so).
---@param attacker_id string|nil
---@param target_id string|nil
---@param ctx table|nil the attack damage context ({ source_context = { attack_result = ... } })
---@return boolean
function Combat.phasing_prevents_attack(attacker_id, target_id, ctx)
    local sc = type(ctx) == "table" and ctx.source_context or nil
    if type(sc) ~= "table" or sc.attack_result ~= "graze" then
        return false
    end
    if type(target_id) ~= "string" or not State.units[target_id] then
        return false
    end
    if not (EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(target_id, "Phasing")) then
        return false
    end
    return not Combat.is_relentless(attacker_id, target_id)
end

---Owner's ruling 2026-12-10: would destroying (one copy of) `item` on `unit_id` end its Relentless? True
---only when the unit has Relentless now and its ONLY source is that item: exactly one Relentless entry
---on the unit, granted by an equipped copy of `item` (the grant id EffectRegistry.attachment_source_prefix
---spells: "<uid>:att:<item>:" or "<uid>:att:<item>#<n>:"). Printed Relentless, a second copy or any other
---source keeps it. The read the bot and the agent view share before a Caldera's Fist pick; the damage
---itself re-reads Combat.is_relentless after the destruction (Combat.relentless_lost).
---@param unit_id string
---@param item string
---@return boolean
function Combat.relentless_ends_with(unit_id, item)
    if type(unit_id) ~= "string" or type(item) ~= "string" then
        return false
    end
    if not (EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(unit_id, "Relentless")) then
        return false
    end
    local unit = State.units[unit_id]
    local n, mine = 0, 0
    local head = unit_id .. ":att:" .. item
    for _, s in ipairs(unit and unit.skills or {}) do
        local name = type(s) == "table" and s.name or s
        if name == "Relentless" then
            n = n + 1
            local by = type(s) == "table" and s.granted_by or nil
            if type(by) == "string" and by:sub(1, #head) == head then
                local nxt = by:sub(#head + 1, #head + 1)
                if nxt == ":" or nxt == "#" then
                    mine = mine + 1
                end
            end
        end
    end
    return n == 1 and mine == 1
end

---Owner's ruling 2026-12-10 (overturns fix round F5; FAQ p24-25, a destroyed item's bonus no longer
---applies to the attack): a hit that started Relentless stops being Relentless the moment its dealer
---loses the skill mid-pipeline -- today only the attacker's own Caldera's Fist destroying Anga-Kith
---Fangs. Called from inside the on_damage_about_to_be_dealt continuation drain. When the dealer still
---has Relentless (printed, or another source survives) nothing changes and it returns false.
---
---Otherwise the flag comes off `payload` and the handlers that SKIPPED on it (tagged
---`relentless_beaten` at registration: Resistance, Shielded, the Aegis aura, Phasing, Protection,
---Martyr's Vexillum, Andravon's Protection, armed wards and Resonant Guard) run again on the live
---payload, in pipeline order. Every other handler already ran once and is not re-run (increases are not
---doubled, Distract / Persist / Caldera's Fist are not asked twice). The continuations the re-run pushes
---(the absorb / prevent prompts) are spliced in right after `after_fn` -- the continuation that is
---draining now -- so they come before the ones still queued (Persist, a later Caldera's Fist), as in a
---normal hit. What this cannot reach: anything decided BEFORE the pipeline (the damage_about_to_be_dealt
---window's ward casts; Rush of Salvation, chosen at the attack) -- see docs/decisions.md.
---@param payload table the on_damage_about_to_be_dealt payload
---@param after_fn function|nil the draining continuation (splice point); nil appends
---@return boolean lost true when the hit stopped being Relentless
function Combat.relentless_lost(payload, after_fn)
    if type(payload) ~= "table" or not payload.relentless then
        return false
    end
    if Combat.is_relentless(payload.relentless_by, payload.target_id) then
        return false
    end
    payload.relentless = nil
    local live = payload.continuations
    local fresh = live and {} or nil
    payload.continuations = fresh
    -- Each handler under its own pcall: this runs inside Caldera's Fist's answer, AFTER the item is
    -- destroyed, and that answer must reach its finish() or the damage drain stalls. A throwing handler
    -- is reported and skipped; the others still run, and `live` is put back on every path.
    local okf, order = pcall(Events._fire_order, "on_damage_about_to_be_dealt")
    for _, entry in ipairs(okf and order or {}) do
        if entry.relentless_beaten then
            local ok, err = pcall(entry.fn, payload)
            if not ok and printToAll then
                printToAll(
                    "[Relentless] a re-run damage handler failed ("
                        .. tostring(entry.source_id)
                        .. "): "
                        .. tostring(err),
                    { r = 1, g = 0.4, b = 0.4 }
                )
            end
        end
    end
    payload.continuations = live
    if live and #fresh > 0 then
        local at = #live
        for i, fn in ipairs(live) do
            if fn == after_fn then
                at = i
                break
            end
        end
        for k, fn in ipairs(fresh) do
            table.insert(live, at + k, fn)
        end
    end
    return true
end

-- =========================================================
-- S284: a defeated attacker deals no damage (owner's decision 2026-12-23)
-- =========================================================
-- July 2026 FAQ, WILL OF THE FORGE: "Follow-up Question: If this unit is
-- attacking, since it was defeated, does it deal damage? A: No." REBOUNDING
-- THROW: a thrower "defeated before resolving that attack (such as by suffering
-- retaliation)" does not get its item back. Until S284 only the Caldera's Fist
-- path applied it; an attacker defeated in a reaction window of its own attack
-- (a swift's damage, Essence Burst off a heal) still dealt its damage. The rule
-- lives here, at the damage site every attack path reaches: an attack's damage
-- whose attacker is defeated at the point the damage would be dealt deals none.
-- S289 (owner 2026-12-23): one removed WITHOUT being defeated (returned to hand)
-- still deals it (Combat.attacker_fallen).

---The attacker whose ATTACK this damage is, or nil: an apply naming the attack
---(`source_context.attack`, every attack path's own damage, a Rush of Salvation
---absorber's share included; Rebounding Throw's throw) or a Trial of Stone swing
---(`attack_swing`). Every other effect's damage names no attack and is not
---judged. (S289: Devastate / Rend are inside the attack's own apply,
---Templates.attack_riders, and judged with it.)
---@param context table|nil the apply_damage context
---@return string|nil
function Combat.attack_damage_attacker(context)
    if type(context) ~= "table" then
        return nil
    end
    local sc = context.source_context
    if (type(sc) == "table" and type(sc.attack) == "table") or context.attack_swing == true then
        return context.source_unit_id
    end
    return nil
end

---S284: true (and how) when this damage is an attack's and its attacker is
---defeated -- at 0 health, or its defeat under way, or off the battlefield
---through its defeat. A Spirit acting through Last Wail stands at 1 health (or
---its own health when defeated standing), so its OWN attack is judged alive;
---the attack it was making when it fell is not.
---S289 (owner 2026-12-23; the ATTACK p12 entry says "defeated"; ECHO OF SARSTAN
---p24: moving the enemy out of range does not stop the damage): an attacker
---removed WITHOUT being defeated (returned to hand) still deals its attack's
---damage. Was (S284): "removed" -- nothing dealt.
---@param context table|nil
---@return boolean fallen
---@return string|nil how "defeated"
function Combat.attacker_fallen(context)
    local aid = Combat.attack_damage_attacker(context)
    if aid == nil then
        return false, nil
    end
    local u = State.units[aid]
    if not u then
        if Combat._defeated_card and Combat._defeated_card[aid] then
            return true, "defeated"
        end
        return false, nil
    end
    if (tonumber(u.health) or 1) <= 0 or u._defeating then
        return true, "defeated"
    end
    return false, nil
end

---S284 fix round: the sids of the activation spell effects armed now.
---@return table<string, boolean>
function Combat._armed_effect_sids()
    local set = {}
    for _, rec in ipairs(State.activation_spell_effects or {}) do
        if type(rec) == "table" and rec.sid ~= nil then
            set[rec.sid] = true
        end
    end
    return set
end

---S284 fix round: the one-shot wards a seat cast on `target_id` while the
---`damage_about_to_be_dealt` window of a damage that is now not dealt was open
---(not in `before`): dropped, handler and record. Their cards prevent damage
---"that would be dealt to an ally from a single source" -- that damage.
---@param target_id string
---@param before table<string, boolean>|nil
function Combat._drop_window_wards(target_id, before)
    if type(before) ~= "table" or not (Spells and Spells.drop_activation_effect) then
        return
    end
    local drop = {}
    for _, rec in ipairs(State.activation_spell_effects or {}) do
        if
            type(rec) == "table"
            and (rec.kind == "prevent_damage" or rec.kind == "resonant_guard")
            and type(rec.data) == "table"
            and rec.data.target_id == target_id
            and not before[rec.sid]
        then
            drop[#drop + 1] = rec.sid
        end
    end
    for _, sid in ipairs(drop) do
        Spells.drop_activation_effect(sid)
    end
end

---S284: the chat and game-log line for an attack whose attacker fell first.
---@param context table
---@param target_id string
---@param attacker_card string|nil the attacker's card, read while it stood
local function _say_attacker_fallen(context, target_id, attacker_card)
    local aid = context.source_unit_id
    local u = aid and State.units[aid]
    local who = (u and u.card_name)
        or attacker_card
        or (aid and Combat._defeated_card and Combat._defeated_card[aid])
        or "The attacker"
    local tu = State.units[target_id]
    local target = (tu and tu.card_name) or tostring(target_id)
    local line = string.format(
        "%s was defeated before its attack's damage was dealt: the attack deals no damage to %s",
        tostring(who),
        target
    )
    if printToAll then
        printToAll(line, { r = 0.85, g = 0.85, b = 0.85 })
    end
    if GameLog and GameLog.note then
        GameLog.note(line)
    end
end

---Apply damage to a unit, sync with TTS model HUD.
---Fires on_damage_about_to_be_dealt pipeline (priority 2 prevention) before applying.
---
---When `on_complete` is provided, the function is treated as ASYNC: any
---absorb-style redirects (Martyr's Vexillum, Protection skill) queued as
---continuations on the damage pipeline are drained — awaiting player input
---if necessary — BEFORE the damage is applied and `on_complete` is fired.
---When `on_complete` is omitted, the function falls back to its legacy
---synchronous contract: `continuations` is never seeded, so absorb handlers
---short-circuit and the function returns once damage is applied. Use the
---async variant for live attack/retaliation paths where the post-damage
---logic must wait for the absorb prompt to resolve.
---
---S24 Stage 8: the FULLY-PREVENTED branch (`amount <= 0` after the pipeline)
---is async on the same terms. `on_damage_prevented` is fired through
---Events.fire_async when — and only when — `on_complete` was supplied, so a
---reaction to prevented damage (Divine Retribution) can suspend the caller's
---tail instead of being clobbered by it. 3-arg callers keep the bare fire.
---
---S28 Stage A3: the `damage_about_to_be_dealt` REACTIVE SWIFT WINDOW is async
---on the same terms, and is the earliest suspension point in the function —
---it runs before the prevention pipeline, because the swifts that answer it
---(Ward of Valcaris, Shield of Andravos, Diehard, Resonant Guard) work by
---registering a handler the pipeline then fires. A 4-arg caller's tail waits
---on the responder's answer; a 3-arg caller keeps the bare two-argument call,
---which check_timing_window's §52 guard short-circuits. See the comment at the
---call site for why that guard meant this window had never once prompted.
---@param target_id string
---@param amount number Damage to deal (positive)
---@param context? table
---@param on_complete? fun() Optional async callback fired after damage applies.
function Combat.apply_damage(target_id, amount, context, on_complete)
    local unit = State.units[target_id]
    if not unit or amount <= 0 then
        if on_complete then
            on_complete()
        end
        return
    end
    context = context or {}
    local async_ok = on_complete ~= nil
    -- S198: Relentless, read here, before any window: carried on the
    -- pipeline payload and on both window contexts below, where each
    -- prevention, absorb and reduction skips on it (increases still apply).
    -- Owner's ruling 2026-12-10: the payload's flag can come OFF during the
    -- continuation drain (Combat.relentless_lost: the attacker's Caldera's
    -- Fist destroyed its only source); the lethal window reads the payload.
    -- `dealt_by` (fix round F2 + F3): the unit whose own ability deals this
    -- damage, for the sites that carry no `source_unit_id` (Bombardment's
    -- splash, Dire, Noxious Fumes, Death Throes' sync arm, Trapjaw Chain).
    -- Only this read uses it, so kill credit, triggers and the log stay as
    -- they were. Builder's ruling, docs/decisions.md.
    local relentless = Combat.is_relentless(context.source_unit_id or context.dealt_by, target_id)

    -- S73 fix round (owner ruling: Mystic Reverberation repeats the PRINTED
    -- effect): the amount the spell ASKED for, recorded at entry -- before any
    -- window, prevention, absorb or Shielded touches it -- so a victim whose
    -- hit was mitigated to 0 is still known to have been in the spell, at the
    -- spell's own number. `damage` (below, at the write) stays what landed.
    -- S284 fix round: recorded only once the entry check below has passed -- a
    -- thrower (Rebounding Throw) or swinger (Trial of Stone) that fell before its
    -- damage asked for nothing, so its target is not "in the spell".

    -- S284: an attack's damage, judged at each point it could still be dealt --
    -- here (the attacker fell in an earlier window of its attack: the declared,
    -- roll or hit window, the pre-damage step), after the
    -- `damage_about_to_be_dealt` window below, and after the pipeline's drain
    -- (Caldera's Fist's [HP] item, an absorb prompt). A fallen attacker's damage
    -- is not dealt, not prevented: no window is offered for it and
    -- `on_damage_prevented` does not fire. The caller's tail runs as for any
    -- damage that is over.
    local fallen_aid = Combat.attack_damage_attacker(context)
    local fallen_au = fallen_aid and State.units[fallen_aid]
    local attacker_card = fallen_au and fallen_au.card_name or nil
    -- a unit standing on this id is not the one remembered as defeated
    if fallen_au and Combat._defeated_card then
        Combat._defeated_card[fallen_aid] = nil
    end
    local function _fallen_stop()
        local fallen = Combat.attacker_fallen(context)
        if not fallen then
            return false
        end
        _say_attacker_fallen(context, target_id, attacker_card)
        if on_complete then
            on_complete()
        end
        return true
    end
    if _fallen_stop() then
        return
    end
    if context.source == "spell" then
        Combat._record_spell_effect(target_id, "requested_damage", amount)
    end

    -- THE THIRD ONE-SHOT LATCH (S28 Stage A3). The two that already exist
    -- guard tails that run AFTER a drain: `applied` brackets everything past
    -- the on_damage_about_to_be_dealt drain, `tail_ran` everything past the
    -- on_lethal_damage drain. Neither can cover the new suspension point,
    -- because that one sits BEFORE the pipeline: both of those latches are
    -- created by the very code a second resume would re-run, so a double
    -- resume would mint a fresh `applied`, a fresh `payload`, a fresh drain,
    -- and apply the damage twice with both existing guards reading false.
    --
    -- It is reachable for the same reason theirs are
    -- (docs/architecture/engine_contracts.md): the swift window resumes us
    -- from inside State.resolve_decision's pcall, so a throw downstream of
    -- this call is swallowed and its raiser re-advanced. `check_timing_window`
    -- already promises exactly-once delivery, and this does not second-guess
    -- it -- it bounds the blast radius of the one failure mode that promise
    -- cannot see.
    local pipeline_ran = false
    local wards_before = nil
    local function _after_pre_window()
        if pipeline_ran then
            return
        end
        pipeline_ran = true

        -- S284: the attacker fell in the `damage_about_to_be_dealt` window (a
        -- swift's damage, Essence Burst off a heal it cast).
        -- S284 fix round: a ward cast in THIS window for this damage -- Ward of
        -- Valcaris, Shield of Andravos, Resonant Guard: "Prevent up to N damage
        -- that would be dealt to an ally from a single source" -- answered the
        -- damage that is now not dealt, so it is spent with it. Left armed, its
        -- one-shot handler would eat the unit's NEXT damage, from another source.
        -- Diehard ("During this activation, that ally's health cannot be reduced
        -- below 1") is not tied to one damage and stays.
        if Combat.attacker_fallen(context) then
            Combat._drop_window_wards(target_id, wards_before)
        end
        if _fallen_stop() then
            return
        end

        -- Phase 2D-2: fire prevention pipeline (Resistance, Shielded, etc.)
        -- Phase 2H-37+ (Vexillum): `continuations` carries async sub-flows that need to
        -- run BEFORE the actual damage is applied — e.g. an absorb-damage prompt
        -- (Martyr's Vexillum, Protection skill). Seeded ONLY when the caller passes
        -- `on_complete`; without that, absorb handlers short-circuit because the
        -- caller has no way to wait for the prompt to resolve, and queueing
        -- silently would let the post-damage flow race past the prompt.
        local payload = Events.fire_pipeline("on_damage_about_to_be_dealt", {
            target_id = target_id,
            amount = amount,
            original_amount = amount,
            source = context.source,
            source_unit_id = context.source_unit_id,
            source_context = context.source_context,
            -- S288: an attack a spell makes a unit perform (Trial of Stone, Rebounding Throw): Empower Spell and
            -- Witchcraft add nothing to it (December 2026 FAQ p36 / p42).
            spell_attack = context.spell_attack == true or nil,
            -- S292 third fix round: a Trial of Stone swing's own record (Cleave's "defeats a nearby enemy"): the
            -- Protection absorb notes there a protector it defeated nearby the swinger (Templates.absorber_fell_nearby)
            swing_note = type(context.swing_note) == "table" and context.swing_note or nil,
            continuations = async_ok and {} or nil,
            relentless = relentless or nil, -- S198
            -- the unit whose Relentless it is, for Combat.relentless_lost (owner's ruling 2026-12-10)
            relentless_by = relentless and (context.source_unit_id or context.dealt_by) or nil,
        })

        -- One-shot guard. _apply_after_continuations is reached from INSIDE the
        -- drain's pcall whenever a continuation resolves inline (Persist calls
        -- done() straight away on non-lethal damage, effects/templates.lua:837), so
        -- the caller's whole post-damage tail — defeat processing,
        -- on_attack_resolved, the attack callback — executes under that pcall. A
        -- throw anywhere in it is swallowed and `_drain(i + 1)` re-enters here,
        -- re-applying the damage and re-firing on_damage_dealt. Mirrors
        -- Combat.process_defeat's `finalized` (:708) and resolve_retaliation's
        -- `tail_ran` (:1049), which guard the same hazard on their own tails.
        local applied = false
        local function _apply_after_continuations()
            if applied then
                return
            end
            applied = true
            -- S284: the attacker fell during the drain -- Caldera's Fist
            -- destroying its [HP] item (July 2026 FAQ, WILL OF THE FORGE: "If
            -- this unit is attacking, since it was defeated, does it deal
            -- damage? A: No."), or a prompt a continuation raised.
            if _fallen_stop() then
                return
            end
            amount = math.max(0, payload.amount)

            -- S126: a caller's damage TALLY (`context.tally`, a table) -- what this
            -- instance counted as dealt AFTER reductions and preventions, an absorb
            -- included. July 2026 FAQ p24, TRIAL OF STONE: "do I count the damage
            -- before or after it is reduced and/or prevented? A: After the damage
            -- is reduced/prevented. ... If damage is absorbed, does it still count
            -- to determine the highest damage? A: Yes." Absorb handlers record
            -- `payload.absorbed_amount`; the landed figure is added at the write.
            local function _tally(landed)
                local t = context.tally
                if type(t) == "table" then
                    t.damage = (t.damage or 0) + (payload.absorbed_amount or 0) + (landed or 0)
                end
                -- S207: the same figure, on the attack it belongs to (Stone's Dominance).
                Combat.note_attack_dealt(context, target_id, (payload.absorbed_amount or 0) + (landed or 0))
            end

            if amount <= 0 then
                -- S24 Stage 8 fix: on_damage_prevented used to fire BARE and
                -- `on_complete()` ran on the very next statement. A handler that
                -- raises a player prompt (Divine Retribution, legacies.lua:1811)
                -- therefore had its prompt CLOBBERED one statement later by the
                -- caller's tail — the attack tail ends in Phases._prompt_action()
                -- (phases.lua:1005), a plain set_pending_decision. Measured from a
                -- real Actions.perform_attack against a Resistance target:
                --   RAISE divine_retribution -> player1   (painted, seat switched)
                --   RAISE action_choose_action -> player2 (one statement later)
                -- and `rescue_on_clobber` did NOT rescue it in practice: the queue
                -- only promotes into an EMPTY slot and every production callback
                -- re-prompts, so the reaction finally surfaced in ROUND 2 during
                -- the initiative bid. Seeding the continuations channel and making
                -- the tail wait for the drain is the actual fix, mirroring the
                -- on_move_resolved conversion at phases.lua:910-956.
                local prevented = {
                    target_id = target_id,
                    original_amount = payload.original_amount,
                    source = context.source,
                    source_unit_id = context.source_unit_id,
                    source_context = context.source_context,
                    -- S292 (owner 2026-12-24, F.md F3a): an attack a spell makes a
                    -- unit perform (Rebounding Throw, Trial of Stone) -- Divine
                    -- Retribution answers it as the attack it is.
                    spell_attack = context.spell_attack == true or nil,
                    -- S125: what took the damage to 0 besides a prevention --
                    -- a reduction (Resistance) or an absorb (Protection) -- for
                    -- Divine Retribution, which needs a FULL prevention.
                    reduced = payload.reduced == true or nil,
                    absorbed = payload.absorbed == true or nil,
                }

                -- 3-arg (bare) callers own no channel — `async_ok` is false, there
                -- is no `on_complete` to defer, and a handler that queued would
                -- hang with nothing to drain it. Stay EXACTLY as before: fire bare
                -- (no `continuations` key on the payload at all, so every handler
                -- takes its sync fallback) and return. Same rule as the
                -- on_damage_about_to_be_dealt payload above and G7.
                _tally(0) -- S126: only an absorb counts (the rest was prevented)
                if not async_ok then
                    Events.fire("on_damage_prevented", prevented)
                    return
                end

                -- Async: seed `continuations`, drain it, and only then run the
                -- caller's tail. `on_complete` fires EXACTLY ONCE —
                -- Events.drain_continuations' `done_ran` latch guards the terminal
                -- (events.lua:245), and the enclosing `applied` latch (above)
                -- blocks a re-entry of this whole branch when the outer
                -- on_damage_about_to_be_dealt drain advances past a swallowed
                -- throw. That is why no THIRD guard is added here: the two that
                -- exist already bracket both re-entry paths.
                --
                -- The argument is dropped deliberately: Events.fire_async hands
                -- its terminal the fire's result, and apply_damage's on_complete
                -- contract is zero-arg.
                Events.fire_async("on_damage_prevented", prevented, function()
                    on_complete()
                end)
                return
            end

            -- The target may have changed health (e.g. itself absorbed via a chained
            -- redirect) during the continuation drain; re-fetch.
            local cur = State.units[target_id]
            if not cur then
                if on_complete then
                    on_complete()
                end
                return
            end
            local pre_damage_health = cur.health

            ---Forward declaration: the damage tail (HUD sync, on_lethal_damage and
            ---its drain, on_damage_dealt, on_complete). Defined immediately below the
            ---latch; assigned rather than declared with `function` so it stays local.
            local _lethal_tail

            -- 🔴 S33 STAGE D -- THE FOURTH ONE-SHOT LATCH IN THIS FUNCTION, and
            -- it OWNS THE HEALTH WRITE. The three that already exist cannot
            -- cover this suspension point for the reason spelled out at
            -- `pipeline_ran` above: each is created by code a second resume
            -- would re-run.
            --
            -- 🔴 THE FIRE MOVED, IT WAS NOT MERELY GIVEN AN ARGUMENT, and that
            -- is what makes `ally_lethal_damage` different from the other seven
            -- conversions. It used to sit THREE LINES BELOW the write and test
            -- the OBSERVED `cur.health <= 0`. Converting in place would have
            -- raised the prompt over a board where the ally was already at 0 --
            -- and, worse, would have made the card's printed effect
            -- unimplementable.
            --
            -- Price of Devotion, in full: "As an ally would suffer lethal
            -- damage, choose another ally within 6 inches to be defeated.
            -- PREVENT THE DAMAGE that would be dealt to the original target, and
            -- it recovers 5 health." With the fire below the write there is
            -- nothing left to prevent -- the best the resolver could do was
            -- restore the captured health afterwards, which is a different
            -- thing that happens to land on the same number. With the write
            -- inside this latch, `damage_prevented` means what it says.
            --
            -- So the predicate is now a PREDICTION -- `pre_damage_health -
            -- amount <= 0` -- computed before anything is written. It is exactly
            -- equivalent to the old observed test (the write is
            -- `max(0, pre - amount)`), so no non-lethal blow gains a window.
            local lethal_window_ran = false
            local function _after_lethal_window(lethal_ctx)
                if lethal_window_ran then
                    return
                end
                lethal_window_ran = true

                -- ⚠️ PREVENTED MEANS THE WRITE NEVER HAPPENS, and the teardown
                -- is the one the fully-prevented branch above already uses --
                -- `on_damage_prevented` plus the caller's tail -- rather than a
                -- second, parallel notion of "prevented" that handlers would
                -- have to learn about separately.
                if lethal_ctx and lethal_ctx.damage_prevented then
                    _tally(0) -- S126: the lethal blow was prevented
                    local prevented_late = {
                        target_id = target_id,
                        original_amount = amount,
                        source = context.source,
                        source_unit_id = context.source_unit_id,
                        source_context = context.source_context,
                        spell_attack = context.spell_attack == true or nil, -- S292 (F3a)
                    }
                    if not async_ok then
                        Events.fire("on_damage_prevented", prevented_late)
                        return
                    end
                    Events.fire_async("on_damage_prevented", prevented_late, function()
                        on_complete()
                    end)
                    return
                end

                -- 🔴 S33 REVIEW FIX -- RE-FETCH, DO NOT WRITE A SNAPSHOT. `cur`
                -- and `pre_damage_health` were captured BEFORE the window; this
                -- runs AFTER it, on the far side of a player decision. Any
                -- reaction can have healed the target (a ward, a heal chained off
                -- the sacrifice), damaged it further, or removed it outright --
                -- and writing `max(0, pre_damage_health - amount)` from the stale
                -- pair then undoes all of it. Measured: a target healed 4 -> 18
                -- inside the window was written to 0 and defeated.
                --
                -- This function already establishes exactly this discipline forty
                -- lines above, at its OTHER suspension point: "The target may have
                -- changed health (e.g. itself absorbed via a chained redirect)
                -- during the continuation drain; re-fetch." Stage D added a third
                -- suspension point and did not follow it.
                cur = State.units[target_id]
                if not cur then
                    if on_complete then
                        on_complete()
                    end
                    return
                end
                local health_before = cur.health
                cur.health = math.max(0, cur.health - amount)
                -- S193 (item 6.13): the game log's damage line, at the one
                -- place damage lands -- what landed, what a prevention took
                -- off (the amount asked for at the pipeline's entry), before
                -- and after.
                if GameLog and GameLog.damage then
                    pcall(
                        GameLog.damage,
                        target_id,
                        amount,
                        health_before,
                        cur.health,
                        payload.original_amount,
                        context
                    )
                end
                -- S132: the context of the damage that took the unit to 0 (read
                -- by process_defeat into the defeat payload's `lethal_context`;
                -- Hit and Run tells an attack's kill from an ability's by it).
                Combat._lethal_ctx[target_id] = (cur.health <= 0) and context or nil
                Combat._lethal_caster[target_id] = nil -- S236
                _tally(amount) -- S126 (Trial of Stone)
                -- S73: THE one place damage lands, so the one place a spell's
                -- damage is recorded on the resolving frame (sync and async
                -- callers both reach this write; a prevented blow never does).
                -- The DEALT amount, overkill included -- the number
                -- on_damage_dealt carries.
                if context.source == "spell" then
                    local spell_frame = Combat._record_spell_effect(target_id, "damage", amount)
                    -- S236: the casting seat of a lethal spell hit (process_defeat's killer_owner)
                    if cur.health <= 0 then
                        Combat._lethal_caster[target_id] = Combat.spell_caster_of(context, spell_frame)
                    end
                end

                -- S126: the `damage_suffered` reactive window -- the damage has
                -- LANDED. July 2026 FAQ p22, RETRIBUTION: "Q: Can I play
                -- Retribution before suffering damage? A: No." `amount` is what
                -- was suffered, overkill included ("The full damage inflicted").
                -- Attack damage only (Retribution's own filter); a 4-arg caller
                -- only, the same dual arming as the two windows above. The tail
                -- runs once whatever the window answers.
                if async_ok and context.source == "attack" and SpellsSwift and SpellsSwift.check_timing_window then
                    local suffered_ran = false
                    SpellsSwift.check_timing_window("damage_suffered", {
                        target_id = target_id,
                        amount = amount,
                        source = context.source,
                        source_unit_id = context.source_unit_id,
                    }, function()
                        if suffered_ran then
                            return
                        end
                        suffered_ran = true
                        _lethal_tail()
                    end)
                    return
                end

                _lethal_tail()
            end

            _lethal_tail = function()
                -- Tail: physical HUD sync + on_damage_dealt + on_complete. On a
                -- lethal hit this is reached from INSIDE the on_lethal_damage
                -- continuation drain's pcall below (a continuation resolves and
                -- chains forward via done()), so a throw anywhere downstream is
                -- swallowed by that pcall and would re-advance the drain -- re-
                -- running this tail and double-firing on_damage_dealt (measured in
                -- S21: 40->32 HP, handlers firing twice). One-shot guard mirrors
                -- _finalize_defeat (process_defeat, ~:727) and resolve_retaliation's
                -- tail_ran.
                --
                -- FAILURE MODE, DOCUMENTED LOUDLY: a continuation that pushes onto
                -- payload.continuations and then never calls done() freezes the game
                -- HERE with NO error printed. pcall only catches throws, not
                -- silence -- a handler that forgets done() (e.g. leaves a
                -- pending_decision unanswered) hangs the drain forever.
                local tail_ran = false
                local function _after_lethal()
                    if tail_ran then
                        return
                    end
                    tail_ran = true

                    -- The HUD sync is SKIPPED when an on_lethal_damage handler took the
                    -- unit out of State.units. Until S220 Everlasting Heart did exactly
                    -- that (it removed the carrier itself, reset the standee's HP bar and
                    -- parked the model, and a bare modify_health(-amount) here then
                    -- re-damaged the restored bar). Since S220 the Heart carrier is
                    -- defeated by the ordinary Combat.process_defeat in the caller (its
                    -- card goes to hand there), so no handler on this event removes a
                    -- unit today; the guard stays for any that would.
                    --
                    -- Syncing a model whose unit has left the table is meaningless in
                    -- general: the handler that removed it owns the model now. The
                    -- ordinary (dominant) lethal path is untouched --
                    -- nothing on this event nils State.units[target_id]; Last Wail
                    -- restores health and leaves the unit in place, and defeat
                    -- processing runs in the CALLER, after this tail. The other two
                    -- on_lethal_damage fire sites (effects/templates.lua Protection
                    -- redirect, effects/legacies.lua Martyr's Vexillum) sync the HUD
                    -- BEFORE they fire and never reach this tail for their own bearer,
                    -- so they are unaffected. G7.
                    local obj = State.units[target_id] and getObjectFromGUID(cur.guid)
                    if obj then
                        HudCompat.modify_health(obj, -amount)
                    elseif State.units[target_id] then
                        -- The unit is STILL ours -- no handler took it over -- and its
                        -- model could not be resolved, so the bar it shows is now
                        -- wrong and will stay wrong: every write to a standee is a
                        -- delta, so a miss here is never made up later.
                        --
                        -- Until now this branch did not exist and the miss was
                        -- completely silent, which is exactly why an S24 live report
                        -- of "engine 18 -> 14, model still 18/18" survived a whole
                        -- session without a cause. Naming the unit and the guid turns
                        -- it into one line of evidence: a guid of the form
                        -- "guid_<uid>" is a unit with no body — the placeholder
                        -- Spells._deploy_unit mints, still in place because
                        -- Spells._claim_summoned_standee has not overwritten it yet
                        -- or its claim failed. Anything else is a binding that went
                        -- stale, or an object that is not a model at all (place_unit
                        -- falls back to the unit's CARD when no standee was dropped).
                        -- HudCompat.resync_health() reports the same thing
                        -- board-wide, after the fact.
                        --
                        -- Beacon-gated (Config.DEBUG_BEACONS), like Bridge's own dbg
                        -- helper: logical-only summons take damage routinely in normal
                        -- play and must not narrate it.
                        if Config and Config.DEBUG_BEACONS and printToAll then
                            printToAll(
                                "[HUD desync] "
                                    .. tostring(target_id)
                                    .. " took "
                                    .. tostring(amount)
                                    .. " but guid "
                                    .. tostring(cur.guid)
                                    .. " resolves to no object -- its HP bar is now stale.",
                                { r = 1, g = 0.7, b = 0.2 }
                            )
                        end
                    end

                    Events.fire("on_damage_dealt", {
                        target_id = target_id,
                        amount = amount,
                        remaining_health = cur.health,
                    })

                    if on_complete then
                        on_complete()
                    end
                end

                if cur.health <= 0 then
                    -- Seed a continuations table (async_ok only -- mirrors
                    -- on_damage_about_to_be_dealt above and process_defeat's
                    -- on_unit_defeated payload) so a handler can defer the tail, e.g.
                    -- to run a "Last Wail" style prompt before HUD sync / on_damage_
                    -- dealt / on_complete fire. Events.fire passes the table by
                    -- reference, so a handler pushing function(done) onto
                    -- lethal_payload.continuations is pushing onto the SAME table
                    -- this site drains below.
                    local lethal_payload = {
                        target_id = target_id,
                        amount = amount,
                        context = context,
                        continuations = async_ok and {} or nil,
                    }
                    Events.fire("on_lethal_damage", lethal_payload)

                    local lethal_continuations = lethal_payload.continuations or {}
                    local function _drain_lethal(i)
                        if i > #lethal_continuations then
                            _after_lethal()
                            return
                        end
                        local ok, err = pcall(lethal_continuations[i], function()
                            _drain_lethal(i + 1)
                        end)
                        if not ok then
                            if printToAll then
                                printToAll(
                                    "[on_lethal_damage continuation #" .. i .. " failed] " .. tostring(err),
                                    { r = 1, g = 0.4, b = 0.4 }
                                )
                            end
                            _drain_lethal(i + 1)
                        end
                    end
                    _drain_lethal(1)
                else
                    _after_lethal()
                end
            end

            -- Phase 2F-1: ally_lethal_damage window (Price of Devotion).
            --
            -- 🔴 S33 STAGE D -- CONVERTED, AND THE FIRE MOVED. See the latch
            -- above for why the predicate is a prediction and why the write is
            -- on the far side of it. This site and `damage_about_to_be_dealt`
            -- are the only callers of either window in the whole engine.
            --
            -- DUAL-ARMED ON `async_ok`, the same flag the rest of this function
            -- uses, and for the same reason: a 3-arg caller has no tail to
            -- suspend, so a prompt raised here would be answered after the
            -- damage had already landed. Bare callers keep the EXACT
            -- two-argument call -- not a third argument that happens to be nil,
            -- which `select("#", ...)` can tell apart and a spec pins.
            if pre_damage_health - amount <= 0 and SpellsSwift and SpellsSwift.check_timing_window then
                local lethal_ctx = {
                    target_id = target_id,
                    amount = amount,
                    pre_damage_health = pre_damage_health,
                    context = context,
                    -- S198: Price of Devotion is not offered. Read off the payload, not the
                    -- entry-time local: the hit may have stopped being Relentless during the
                    -- drain (Combat.relentless_lost, owner's ruling 2026-12-10).
                    relentless = payload.relentless or nil,
                }
                if async_ok then
                    SpellsSwift.check_timing_window("ally_lethal_damage", lethal_ctx, function()
                        _after_lethal_window(lethal_ctx)
                    end)
                    return
                end
                SpellsSwift.check_timing_window("ally_lethal_damage", lethal_ctx)
                _after_lethal_window(lethal_ctx)
                return
            end

            _after_lethal_window(nil)
        end

        local continuations = payload.continuations or {}
        local function _drain(i)
            if i > #continuations then
                _apply_after_continuations()
                return
            end
            local ok, err = pcall(continuations[i], function()
                _drain(i + 1)
            end)
            if not ok then
                if printToAll then
                    printToAll(
                        "[on_damage_about_to_be_dealt continuation #" .. i .. " failed] " .. tostring(err),
                        { r = 1, g = 0.4, b = 0.4 }
                    )
                end
                _drain(i + 1)
            end
        end
        _drain(1)
    end

    -- Phase 2F: reactive swift window before the damage pipeline.
    --
    -- 🔴 S28 Stage A3 — THIS WINDOW HAD NEVER PROMPTED IN A REAL GAME. The call
    -- was bare (two arguments), and check_timing_window's §52 guard
    -- (effects/spells_swift.lua) short-circuits whenever `on_done` is nil and
    -- no State._decision_auto_resolver test hook is installed:
    --
    --     if on_done == nil and not State._decision_auto_resolver then
    --         deliver({ responded = false }); return
    --
    -- Every spec installs that hook, so the window resolved in tests and
    -- nowhere else. Six printed cards were dead from a seat -- Ward of
    -- Valcaris, Shield of Andravos, Diehard, Resonant Guard, Retribution and
    -- Echo of Sarstan. This site and the `ally_lethal_damage` window further
    -- down are the ONLY callers of either window in the whole engine, and both
    -- were bare.
    --
    -- ⚠️ THE SECOND HALF OF THIS PARAGRAPH IS RETIRED, AND THE RETRACTION IS THE
    -- POINT. It used to read "`ally_lethal_damage` (Price of Devotion) is
    -- deliberately left bare here: it fires AFTER `cur.health` has already been
    -- written, so suspending on it needs the fire moved as well, which is a
    -- change of a different shape and is not in this task." S33 Stage D is that
    -- change: the fire MOVED above the write, a fourth latch owns the write, and
    -- the window now prompts. See `_after_lethal_window` further down.
    --
    -- DUAL-ARMED ON `async_ok`, the same flag that decides whether the pipeline
    -- gets a `continuations` channel, and for the same reason: a 3-arg caller
    -- has no tail to suspend, so a prompt raised here would be answered after
    -- the damage had already landed. Bare callers therefore keep the EXACT
    -- two-argument call they had -- not a third argument that happens to be
    -- nil, which `select("#", ...)` can tell apart and a spec pins.
    --
    -- ORDER IS LOAD-BEARING: the prevention swifts work by registering a
    -- one-shot on_damage_about_to_be_dealt handler (prevent_damage,
    -- floor_health, resonant_guard), so the window has to finish BEFORE
    -- Events.fire_pipeline runs -- which is exactly what resuming into
    -- _after_pre_window preserves.
    --
    -- KNOWN LIMIT, INHERITED NOT INTRODUCED: check_timing_window raises its
    -- swift_reaction with a plain State.set_pending_decision, whose on_refused
    -- covers a RENDER failure but not DISPLACEMENT -- state.lua gates the
    -- rescue/refuse block on `_queued`, a stamp only State.enqueue_decision
    -- writes. So a swift_reaction clobbered by an unrelated raiser chains back
    -- to nobody and this damage stalls silently. Every CPS caller of that
    -- function already carries the same exposure (effects/spells.lua's counter
    -- window, effects/legacies.lua); converting the raiser is a change to all
    -- eleven windows at once and does not belong in this task.
    -- S284 fix round: the activation effects armed before the window opens, so
    -- check B can tell the wards cast in it (Combat._drop_window_wards).
    wards_before = Combat._armed_effect_sids()
    if SpellsSwift and SpellsSwift.check_timing_window then
        local pre_window_context = {
            target_id = target_id,
            amount = amount,
            source = context.source,
            source_unit_id = context.source_unit_id,
            relentless = relentless or nil, -- S198: no ward is offered
        }
        if async_ok then
            SpellsSwift.check_timing_window("damage_about_to_be_dealt", pre_window_context, function()
                -- The {responded, cancelled} result is dropped deliberately.
                -- "Cancelled" is a counter-spell concept and no swift in this
                -- window can cancel the damage by returning it; the ones that
                -- reduce it do so through the pipeline that runs next.
                _after_pre_window()
            end)
            return
        end
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", pre_window_context)
    end

    _after_pre_window()
end

---Apply damage to a sequence of targets, one at a time, running the standard
---defeat check after each, then invoking on_complete once the whole list is
---done. Each target's damage is driven with an on_complete callback, so the
---continuations table is always seeded — this is what lets the defer-pattern
---reactive skills (Persist, Protection) fire on non-attack damage sources
---(spells, splash, on-attack bonus damage). Sequencing matters for AoE: a
---later target's survive-prompt is not raised until the earlier target's
---prompt has fully resolved (single-slot State.pending_decision). When no
---prompt is pending the whole chain still completes synchronously, so callers
---that ran bare `apply_damage` loops keep identical observable behavior.
---Mirrors the retaliation `_post_retal` threading pattern.
---@param targets string[] Ordered unit ids to damage.
---@param amount_or_fn number|fun(tid:string):number Fixed amount, or per-target.
---@param context table Damage context ({ source = ... }), forwarded to apply_damage.
---@param killer_id string|nil Credited as the killer on any defeat.
---@param on_complete fun()|nil Called once after every target has resolved.
function Combat.apply_damage_seq(targets, amount_or_fn, context, killer_id, on_complete)
    local i = 0
    local function step()
        i = i + 1
        local tid = targets[i]
        if not tid then
            if on_complete then
                on_complete()
            end
            return
        end
        if not State.units[tid] then
            step()
            return
        end
        local amt = (type(amount_or_fn) == "function") and amount_or_fn(tid) or amount_or_fn
        Combat.apply_damage(tid, amt, context, function()
            if State.units[tid] and Combat.check_defeat(tid) then
                -- Thread step() through the defeat so a nested on-defeat prompt
                -- (this target's own Death Throes hitting a Persist neighbor)
                -- fully resolves before the next target is damaged — the
                -- sequence stays serialized on the single decision slot.
                Combat.process_defeat(tid, killer_id, step)
            else
                step()
            end
        end)
    end
    step()
end

-- =========================================================
-- The per-cast `affected` record (S73, the replay seam)
-- =========================================================

---The frame types that RECORD what a spell did: a cast (`spell` -- the channel
---door, the proactive swift, Spell Recall), a reactive swift (`swift`) and a
---replay (`spell_replay`, Spells.replay_effect).
local _RECORDING_FRAMES = { spell = true, swift = true, spell_replay = true }

---Note a spell-sourced heal or damage on the TOP ResolutionStack frame's
---`context.affected[unit_id][field]` (S73). The top frame is the spell
---resolving right now -- a nested counter-swift or a replay included -- the
---same rule the S72 `healed` list follows. Returns the frame it wrote to, or
---nil when no recording frame is on top. Nil-guarded: a spec may load combat
---without effects.resolution.
---@param unit_id string
---@param field string "damage"|"healed" (landed) | "requested_damage"|"requested_heal" (asked, at entry)
---@param amount number
---@return table|nil frame
function Combat._record_spell_effect(unit_id, field, amount)
    if not (ResolutionStack and ResolutionStack.peek) then
        return nil
    end
    local top = ResolutionStack.peek()
    if type(top) ~= "table" or not _RECORDING_FRAMES[top.type] or type(top.context) ~= "table" then
        return nil
    end
    local affected = top.context.affected
    if type(affected) ~= "table" then
        affected = {}
        top.context.affected = affected
    end
    local rec = affected[unit_id]
    if not rec then
        rec = { damage = 0, healed = 0 }
        affected[unit_id] = rec
    end
    rec[field] = (rec[field] or 0) + (amount or 0)
    return top
end

-- =========================================================
-- Health recovery
-- =========================================================

---Recover health for a unit, capped at max_health. Syncs HUD.
---Fires on_heal_amount pipeline to allow modifiers (Empower Healing).
---@param unit_id string
---@param amount number Health to recover (positive)
---@param context? table {source?, source_unit_id?}
function Combat.recover_health(unit_id, amount, context)
    local unit = State.units[unit_id]
    if not unit or amount <= 0 then
        return
    end
    context = context or {}
    -- S73 fix round: the heal the spell ASKED for, before Empower Healing and
    -- the max-health cap (see apply_damage's `requested_damage`); `healed`
    -- below stays what was actually recovered.
    if context.source == "spell" then
        Combat._record_spell_effect(unit_id, "requested_heal", amount)
    end

    -- Phase 2E: fire heal amount pipeline (Empower Healing etc.)
    -- skill_name is forwarded so condition-style gates (e.g. Martyr's
    -- Vexillum's Regeneration-only-with-allies-nearby) can identify the
    -- specific skill that triggered the heal.
    local heal_payload = Events.fire_pipeline("on_heal_amount", {
        unit_id = unit_id,
        amount = amount,
        source = context.source,
        source_unit_id = context.source_unit_id,
        skill_name = context.skill_name,
    })
    amount = math.max(0, heal_payload.amount)

    if amount <= 0 then
        return
    end

    local old_health = unit.health
    unit.health = math.min(unit.max_health, unit.health + amount)
    local actual = unit.health - old_health

    if actual > 0 then
        local obj = getObjectFromGUID(unit.guid)
        if obj then
            HudCompat.modify_health(obj, actual)
        end

        -- S72 (RP-11 / D-9): the per-cast record. A spell-sourced heal is noted on
        -- the TOP ResolutionStack frame -- the cast resolving right now, a nested
        -- counter-swift included -- so that cast's `on_spell_resolved` can say
        -- which allies "recovered health from" it (Essence Burst reads it ONCE per
        -- spell, at resolution). Inside `actual > 0`: a heal that recovered
        -- nothing is not a recovery. Skill heals carry no "spell" source, so they
        -- are excluded by construction. Nil-guarded: a spec may load combat
        -- without effects.resolution.
        --
        -- S73: the same top frame also gets `affected[uid].healed += actual`
        -- (Combat._record_spell_effect), and a `spell_replay` frame
        -- (Spells.replay_effect) is a recording frame too -- so a replay's heal
        -- lands in the replay's record, never in the cast beneath it.
        if context.source == "spell" then
            local top = Combat._record_spell_effect(unit_id, "healed", actual)
            local healed = top and top.context.healed
            if type(healed) == "table" then
                local listed = false
                for _, uid in ipairs(healed) do
                    if uid == unit_id then
                        listed = true
                        break
                    end
                end
                if not listed then
                    table.insert(healed, unit_id)
                end
            end
        end

        Events.fire("on_health_recovered", {
            unit_id = unit_id,
            amount = actual,
            health = unit.health,
            source = context.source,
            -- S194: what healed, for the game log's heal line
            skill_name = context.skill_name,
            source_unit_id = context.source_unit_id,
        })
    end
end

-- =========================================================
-- Defeat
-- =========================================================

---Check if a unit is defeated (health ≤ 0).
---@param unit_id string
---@return boolean
function Combat.check_defeat(unit_id)
    local unit = State.units[unit_id]
    return unit ~= nil and unit.health <= 0
end

---S110: settle the defeat of an ABSORBER after an absorb-style redirect wrote
---its health (the Protection skill, effects/templates.lua; Martyr's Vexillum,
---effects/legacies.lua). Those handlers write the absorber's health directly
---inside the ORIGINAL target's on_damage_about_to_be_dealt drain, and
---Combat.apply_damage's caller only ever checks the original target -- so an
---absorber taken to 0 stayed on the board at 0 hp, activatable, with no
---mastery paid and its relic still carried (play-test, S110).
---
---Called from the absorb continuation BEFORE its done(), so -- as for Rush of
---Salvation (actions.lua, S55 review #5) -- the absorber's defeat is fully
---processed before the overflow lands on the original target. process_defeat
---delivers `on_complete` exactly once and owns the s45 active-unit teardown.
---@param absorber_id string
---@param killer_id string|nil the damage's source unit (mastery credit)
---@param on_complete fun() fired once, defeated or not
---@return boolean defeated
function Combat.settle_absorber_defeat(absorber_id, killer_id, on_complete)
    if Combat.check_defeat(absorber_id) then
        Combat.process_defeat(absorber_id, killer_id, on_complete)
        return true
    end
    on_complete()
    return false
end

---S121: `Combat.award_item_destroyed_mastery` (S53 / CA-30) is REMOVED. July 2026
---FAQ p4 Errata RULEBOOK, ITEMS: "In this version of the rules (July 2026),
---destroying items does not grant mastery." FAQ p12 ITEMS, p22 SHATTER and p25
---WILL OF THE FORGE answer "No" for an item destroyed without its bearer's
---defeat, by the opponent, and by its own owner.

---S121: the mastery a defeat pays the defeated unit's opponent. July 2026
---rulebook p16: "When a unit is defeated, the opponent gains mastery equal to
---the defeated unit's cost." The unit card's echo cost and nothing else (no
---attachment term). The ONE formula for every defeat path: process_defeat's
---sweep, Gift of Flesh's half-award (effects/spells.lua) and Everlasting
---Heart's award (effects/legacies.lua). 0 for an unknown card / no cost.
---@param card_name string|nil the defeated unit's card name
---@return integer mastery
function Combat.defeat_mastery(card_name)
    local card = CARD_DB and type(card_name) == "string" and CARD_DB[card_name]
    local cost = card and card.echo_cost
    if type(cost) ~= "number" or cost <= 0 then
        return 0
    end
    return cost
end

---S220: the relic whose carrier's card returns to hand on its defeat.
Combat.EVERLASTING_HEART = "Everlasting Heart"

---S220: does the defeat of `unit` send its card to its owner's HAND (Everlasting
---Heart: "When this unit is defeated, if it's not a Seeker, return it to its owner's
---hand.")? True for a non-Seeker unit that carries the Heart, or one already marked
---by the defeat that started for it (`unit._heart_return`, serialized with the unit
---so a reload mid-defeat keeps the answer even if the relic has left the carrier
---since). The carrier IS defeated (July 2026 FAQ p20 EVERLASTING HEART): every defeat
---ability fires; only the card's destination changes.
---@param unit table|nil
---@return boolean
function Combat.heart_returns_to_hand(unit)
    if type(unit) ~= "table" then
        return false
    end
    if unit._heart_return == true then
        return true
    end
    -- S257: the initiative seat chose Reaper's Edge's banish for this defeat.
    if unit._heart_choice == "banish" then
        return false
    end
    local card = CARD_DB and CARD_DB[unit.card_name]
    if card and card.card_type == "seeker" then
        return false
    end
    for _, att in ipairs(unit.attachments or {}) do
        if att == Combat.EVERLASTING_HEART then
            return true
        end
    end
    return false
end

---S257: does a Reaper's Edge kill of an Everlasting Heart carrier put both
---effects on this defeat (Reaper's Edge: "Non-Seeker enemies defeated by this
---unit are banished."; the Heart: "return it to its owner's hand")? True for a
---non-Seeker Heart carrier not yet decided, killed by an enemy carrying Reaper's
---Edge.
---@param unit table|nil
---@param killer_id string|nil
---@return boolean
function Combat.heart_reaper_clash(unit, killer_id)
    if type(unit) ~= "table" or unit._heart_return == true or unit._heart_choice ~= nil then
        return false
    end
    if not Combat.heart_returns_to_hand(unit) then
        return false
    end
    local killer = killer_id and State.units[killer_id]
    if not killer or killer.owner == unit.owner then
        return false
    end
    for _, att in ipairs(killer.attachments or {}) do
        if att == "Reaper's Edge" then
            return true
        end
    end
    return false
end

---S257: the branch a bot seat holding the initiative takes: its own card back
---("heart") when it owns the Heart carrier, the banish when it owns the Reaper's
---Edge unit.
---@param seat string
---@param unit table
---@param killer_id string
---@return string "heart"|"banish"
function Combat.heart_reaper_bot_pick(seat, unit, killer_id)
    local killer = State.units[killer_id]
    if seat == (unit._entrapped_true_owner or unit.owner) then
        return "heart"
    end
    if killer and seat == killer.owner then
        return "banish"
    end
    return "heart"
end

---S257: say which effect resolves first.
---@param seat string|nil the seat that chose
---@param card_name string
---@param branch string "heart"|"banish"
local function _say_heart_choice(seat, card_name, branch)
    if not printToAll then
        return
    end
    local color = (seat and State.players[seat] and State.players[seat].color) or tostring(seat or "?")
    local what
    if branch == "banish" then
        what = "Reaper's Edge first: " .. tostring(card_name) .. " is banished."
    else
        what = "Everlasting Heart first: " .. tostring(card_name) .. " returns to its owner's hand."
    end
    printToAll("[Reaper's Edge / Everlasting Heart] " .. tostring(color) .. " chooses " .. what, { 0.6, 0.9, 0.7 })
end

---S257 (owner, 2026-12-16; rules 14.4: "Different owners -> initiative player
---chooses WHICH PLAYER resolves ALL their effects first"): ask the seat holding
---the initiative which resolves first. `on_branch(branch)` runs exactly once,
---with "heart" or "banish". A bot seat answers itself (no prompt); no
---initiative, or a prompt that cannot be shown, keeps the Heart (the behaviour
---before the ruling). Raised through the generic `ability_choice`.
---@param unit_id string
---@param killer_id string
---@param on_branch fun(branch: string)
function Combat.ask_heart_or_reaper(unit_id, killer_id, on_branch)
    local unit = State.units[unit_id]
    local card_name = unit and unit.card_name
    local seat = State.initiative
    local answered = false
    local function finish(branch)
        if answered then
            return
        end
        answered = true
        branch = (branch == "banish") and "banish" or "heart"
        _say_heart_choice(seat, card_name, branch)
        on_branch(branch)
    end
    if not unit or (seat ~= "player1" and seat ~= "player2") then
        finish("heart")
        return
    end
    if State.bot_picks and State.bot_picks(seat) then
        finish(Combat.heart_reaper_bot_pick(seat, unit, killer_id))
        return
    end
    if not (Templates and Templates.ability_choice) then
        finish("heart")
        return
    end
    local ok = pcall(Templates.ability_choice, {
        player_key = seat,
        unit_id = unit_id,
        source = "Reaper's Edge / Everlasting Heart",
        card_name = card_name,
        title = "Which resolves first?",
        text = tostring(card_name)
            .. " carries Everlasting Heart and was defeated by a unit carrying Reaper's Edge."
            .. " You hold the initiative: choose which effect resolves first.",
        options = {
            { key = "heart", label = "Everlasting Heart: the card returns to its owner's hand" },
            { key = "banish", label = "Reaper's Edge: the card is banished" },
        },
        default = "heart",
        on_choice = function(key)
            finish(key)
        end,
    })
    if not ok then
        finish("heart")
    end
end

---S220: the one chat line of a Heart carrier's defeat: "[Everlasting Heart] <Color>
---<unit> was defeated — <Opp> gains N mastery; the card returns to hand." (the
---mastery clause only when N > 0).
---@param owner string the defeated unit's owner
---@param card_name string
---@param awarded number|nil the mastery the opponent gained for the unit
function Combat.say_heart_return(owner, card_name, awarded)
    if not printToAll then
        return
    end
    local opponent = (owner == "player1") and "player2" or "player1"
    local color = (State.players[owner] and State.players[owner].color) or owner
    local award = ""
    if type(awarded) == "number" and awarded > 0 then
        local paid = (State.players[opponent] and State.players[opponent].color) or opponent
        award = " — " .. tostring(paid) .. " gains " .. tostring(awarded) .. " mastery"
    end
    printToAll(
        "[Everlasting Heart] "
            .. tostring(color)
            .. " "
            .. tostring(card_name)
            .. " was defeated"
            .. award
            .. "; the card returns to hand.",
        { 0.6, 0.9, 0.7 }
    )
end

---Lose the relic a defeated unit was carrying: §11 Losing Relics, entire.
---
---EXTRACTED VERBATIM from Combat.process_defeat's own sweep, which was the only
---place it ran until S44. The engine has a SECOND defeat that never reaches
---that sweep: Gift of Flesh (effects/spells.lua) reads "It is defeated" on the
---printed card and fires `on_unit_defeated` ITSELF rather than routing through
---process_defeat, so a Gift of Flesh on a relic-carrier orphaned the relic
---card, spawned no husk, and pushed the relic NAME nowhere -- the logical and
---physical relic decks then disagreed by one card for the rest of the game, and
---the owner paid no penalty at all (CA-53 / ruling R-S44-3; the card's "half the
---mastery" clause modifies the OPPONENT'S GAIN, not this penalty).
---@param unit_id string|nil the defeated unit; used only in the beacons
---@param unit table|nil the defeated unit. Reads `owner`, `attachments`,
---        `attachment_guids`, `relic_card_guid`, `guid` and `position`.
---@param death_pos table|nil an ALREADY-CAPTURED `{x, y, z}`. Absent means read
---        it here, exactly as the sweep always has (the standee's post-physics
---        world position, falling back to the unit's logical one). Both
---        production callers pass nothing: the sweep because computing it
---        unconditionally would fire the "no readable death position" beacon for
---        every non-carrier, and Gift of Flesh because it calls this BEFORE
---        `Spells._release_unit_model` parks the standee, so the same read
---        resolves the same position.
---@param opts table|nil S44 fix round 2, ruling R-S44-6. Two keys, both absent
---        for the two DEFEAT callers, which are byte-for-byte unchanged:
---         * `penalty = false` skips the owner's mastery line. S121: NO
---           production caller passes it any more -- July 2026 rulebook p17
---           extends the −10 to a carrier "removed from the battlefield for any
---           other reason" (Deadly Bargain's banish, Decree of Valcaris' and
---           Demanifest's return to hand). Kept for drivers only.
---         * `relic = { name = string, guid = string|nil }` names the relic
---           explicitly INSTEAD of scanning `unit.attachments`. The banish path
---           has already stripped the kit off the ally by the time it knows
---           whether a Spirit took the relic, so the scan below would find
---           nothing; the caller holds the snapshot entry and hands it over.
---        S45 adds a third:
---         * `event_label = string` (default `"defeat"`) is the WORD the three
---           chat lines below use for what happened to the carrier. There are
---           FIVE production callers and only two of them are defeats
---           (combat.lua's own sweep and Gift of Flesh, whose printed card says
---           "It is defeated" -- R-S44-3); Deadly Bargain BANISHES its ally and
---           Decree of Valcaris returns it to its owner's HAND. Until S45 every
---           line said "defeated", so a seat that Decreed a relic carrier read
---           "Carrier deployed_3 defeated" about a unit sitting in its own hand.
---           S46 (R-S46-3) adds the fifth: Demanifest
---           (`Spells._return_unit_to_hand`) returns the unit to its owner's
---           hand and LOSES its relic here -- `event_label = "return to hand"`,
---           `penalty = false`, the relic named explicitly from the snapshot,
---           and a `death_pos` nudged off the vacated square by
---           `Endgame.free_husk_position_near` (or nil when the unit's position
---           is unreadable, so the standee read below still runs).
---        S220 adds a fourth:
---         * `quiet_return = true` drops the "<relic> returns to deck on
---           carrier <event>." line (an Everlasting Heart carrier's defeat
---           prints its own one line instead). Warnings still print.
---@return boolean lost true when the unit was carrying a relic
function Combat.lose_relic_on_defeat(unit_id, unit, death_pos, opts)
    if type(unit) ~= "table" then
        return false
    end
    opts = opts or {}
    -- S257: "Owner loses 10 mastery" (rules 11) -- the card's owner, the true
    -- owner of a unit controlled through Entrap the Mind (FAQ: "just an ally",
    -- not one the controller owns).
    local owner = unit._entrapped_true_owner or unit.owner
    -- Default is byte-identical to the pre-S45 text for both defeat callers, and
    -- `spec/s45_ca56_spec.lua` pins that ("keeps the 'Returning relic' beacon
    -- text unchanged"). An empty string falls back too: a caller that means
    -- "say nothing about the event" has no way to express it here, and an empty
    -- word would print "on carrier ." at the table.
    local event_label = "defeat"
    if type(opts.event_label) == "string" and opts.event_label ~= "" then
        event_label = opts.event_label
    end
    -- Check for relic (attachment with card_type == "relic").
    -- `relic_index` is its POSITION in unit.attachments, which is the key
    -- into the parallel `unit.attachment_guids` — see the GUID resolution
    -- below. Captured here because this is the only loop that knows it.
    --
    -- SKIPPED ENTIRELY when the caller named the relic (`opts.relic`): a relic
    -- that has already been unequipped is in no list this loop could read, and
    -- a caller that has to prove it holds one is a better authority than a scan
    -- over a unit that is already leaving.
    local has_relic = false
    local relic_name = nil
    local relic_index = nil
    if type(opts.relic) == "table" and type(opts.relic.name) == "string" and opts.relic.name ~= "" then
        has_relic = true
        relic_name = opts.relic.name
    elseif unit.attachments then
        for i, att_name in ipairs(unit.attachments) do
            local att_data = CARD_DB and CARD_DB[att_name]
            if att_data and att_data.card_type == "relic" then
                has_relic = true
                relic_name = att_name
                relic_index = i
                break
            end
        end
    end

    if not has_relic then
        return false
    end

    -- S69 S2b: the relic is leaving this unit without an unequip, so a relic
    -- whose trigger is a bare Events entry (Trapjaw Chain) is taken off here
    -- rather than lingering until its own fire-time guard notices. HERE, not
    -- at `_after_defeat_window`'s `Events.off(unit_id)`: every defeat reaches
    -- this unconditionally (and so do the four effects/spells.lua removals),
    -- and a relic is the only way a unit carries the chain. The guard in
    -- EffectRegistry._arm_trapjaw stays as the backstop (e.g. the Cleave
    -- force-clean, where process_defeat threw before reaching here).
    if EffectRegistry and EffectRegistry.off_attachment_handlers then
        EffectRegistry.off_attachment_handlers(unit_id)
    end

    -- Owner loses mastery
    if opts.penalty ~= false then
        local before = State.players[owner].mastery
        State.players[owner].mastery = math.max(0, State.players[owner].mastery - Config.RELIC_CARRIER_MASTERY_PENALTY)
        -- S262: the table cue shows what was really lost (clamped at 0: nothing
        -- when the owner had none). Here, where it is charged, not at
        -- on_unit_defeated: a relic Back for More takes in the later
        -- enemy_defeated window never reaches this line. Cosmetic, read-only,
        -- pcall'd; absent in a build without lua/cues.lua.
        local cues = rawget(_G, "Cues")
        if type(cues) == "table" and type(cues.relic_penalty) == "function" then
            pcall(cues.relic_penalty, unit_id, before - State.players[owner].mastery, unit)
        end
        -- S403 (planeval15 game 005: "mastery dropped by 10 with no event line"): the chat says the loss (rules 11:
        -- "Owner loses 10 mastery"), as a claim's "+10 Mastery (now N)" line is said. Only what was really lost.
        local lost = before - State.players[owner].mastery
        if lost > 0 and printToAll then
            pcall(function()
                local seat_w = (Endgame and Endgame._seat_word) and Endgame._seat_word(owner)
                    or tostring((State.players[owner] and State.players[owner].color) or owner)
                printToAll(
                    seat_w
                        .. " loses "
                        .. tostring(lost)
                        .. " Mastery (now "
                        .. tostring(State.players[owner].mastery)
                        .. "): its relic carrier "
                        .. tostring(unit.card_name or unit_id)
                        .. " lost "
                        .. tostring(relic_name)
                        .. " ("
                        .. event_label
                        .. ").",
                    { 1, 0.85, 0.3 }
                )
            end)
        end
    end

    -- The CALLER may already hold the position (a defeat that has to read it
    -- before releasing the model). Only read it ourselves when it does not.
    if type(death_pos) ~= "table" then
        -- Capture death position. Prefer the standee's actual world
        -- position (post-physics) so the husk lands exactly where the
        -- player saw the unit die; fall back to the engine's logical
        -- position if the standee can't be resolved (e.g. headless
        -- tests). Movement.xyz reads either position shape — raw
        -- pos[1]/pos[2]/pos[3] indexing silently drops the position when
        -- the carrier was ever force-pushed/pulled/teleported.
        local dux, duy, duz = Movement.xyz(unit.position)
        death_pos = { dux, duy, duz }
        -- Item 2 (code review follow-up to A3): Movement.xyz(nil) returns
        -- nil,nil,nil (not a throw), so an unreadable unit.position now
        -- silently produces an EMPTY death_pos table instead of raising.
        -- Do not default the position (relocating a husk to the origin
        -- is a different silent-wrong-data bug) and do not throw (this
        -- runs inside process_defeat's continuation drain — an error
        -- here would re-advance the chain and re-run non-idempotent
        -- side effects, the S19 hazard the `finalized` guard exists to
        -- prevent). Surface it loudly instead so it's diagnosable.
        if death_pos[1] == nil and printToAll then
            printToAll(
                "[Combat] process_defeat: relic carrier "
                    .. tostring(unit_id)
                    .. " has no readable death position (unit.position was nil/unreadable) — "
                    .. "husk will spawn with a lost position.",
                { 1, 0.7, 0.3 }
            )
        end
        -- S97 review MAJOR-1: while a walk animates this standee its physical
        -- spot is the glide's (the origin during the start pause, then a point
        -- en route), not where the unit died; unit.position is.
        local in_motion = Bridge and Bridge.standee_in_motion and Bridge.standee_in_motion(unit.guid)
        if unit.guid and getObjectFromGUID and not in_motion then
            local standee = getObjectFromGUID(unit.guid)
            if standee and standee.getPosition then
                local ok_pos, sp = pcall(function()
                    return standee.getPosition()
                end)
                if ok_pos and sp then
                    death_pos = {
                        sp.x or sp[1] or death_pos[1],
                        sp.y or sp[2] or death_pos[2],
                        sp.z or sp[3] or death_pos[3],
                    }
                end
            end
        end
    end

    -- Which physical Card is this relic?
    --
    -- 🔴 THE SAME FACT IS STORED TWICE, and only one copy is
    -- maintained by every path. `unit.relic_card_guid` is written in
    -- exactly one place (Bridge.attach_relic_to_unit); the parallel
    -- `unit.attachment_guids[relic_index]` is carried across by
    -- EffectRegistry.unequip_attachment/equip_attachment, which is how
    -- a relic actually MOVES between units. So after the deploy-phase
    -- swap the receiving carrier has no `relic_card_guid` at all, and
    -- the giver keeps one naming a card that is now under someone
    -- else. Reading the field alone skipped the return entirely (the
    -- relic card sat orphaned on the board while Endgame.spawn_husk
    -- still pushed its NAME to the logical deck bottom — the two decks
    -- then disagree by one card for the rest of the game).
    --
    -- BINDING FIRST, field second. The binding is the copy the
    -- relic-moving paths maintain, and equip_attachment always settles
    -- it — to "" when the caller had no GUID to give (the Everkeep
    -- Reliquary swap re-equips two-arg), never to a stale one. So the
    -- field only wins where the binding is genuinely absent: the
    -- Everkeep swap, and saves written before the binding existed.
    local relic_guid = nil
    if type(opts.relic) == "table" then
        -- S44 / R-S44-6: the caller's snapshot entry IS the binding, read off
        -- `attachment_guids` before the strip rebuilt the list. It stands in the
        -- binding's place in the same precedence, so the `relic_card_guid`
        -- fallback below still applies behind it.
        relic_guid = opts.relic.guid
    elseif EffectRegistry and EffectRegistry.attachment_guid and relic_index then
        relic_guid = EffectRegistry.attachment_guid(unit, relic_index)
    end
    if not relic_guid or relic_guid == "" then
        relic_guid = unit.relic_card_guid
    end

    -- The VISUAL MIRROR of the relic's return: walk the physical Card to the
    -- relic deck so it doesn't sit orphaned under the dead unit's card slot.
    -- The LOGICAL half (`table.insert(State.relic_deck, relic_name)`) is not
    -- here at all — it is a tail of `Endgame.spawn_husk`, which is why the
    -- caller below runs that FIRST and only mirrors what it actually did.
    --
    -- A closure rather than two copies because both husk arms below need it and
    -- they need it to be the same text: the two beacons here are matched by
    -- spec (spec/combat_spec.lua's "relic card GUID on carrier defeat" block,
    -- spec/s45_ca56_spec.lua) and a divergent second copy would read as a
    -- different event in the chat log.
    --
    -- ⚠️ "THE TWO DECKS AGREE" IS NOT UNCONDITIONAL, and S45 only made it true
    -- on the abort arm. It still does NOT hold on the `elseif` below: the husk
    -- spawned, so `Endgame.spawn_husk` has already pushed the relic NAME, and
    -- this closure moves no card because nothing names one -- the logical deck is
    -- one ahead of the physical one, deliberately (the engine cannot move a card
    -- it cannot identify), and the orphan beacon's "Return it to the deck by
    -- hand" is what reconciles it. Same residue when `Bridge` is absent
    -- entirely, and when `Bridge.return_relic_to_deck` cannot resolve the GUID
    -- (it beacons for itself at bridge.lua:~9925 and returns nothing, so unlike
    -- `_destroy_unreceived_kit` this site has no return value to read).
    local function mirror_relic_card_to_deck()
        if Bridge and Bridge.return_relic_to_deck then
            if relic_guid and relic_guid ~= "" then
                -- S193 (online fix 5.2): the table hears the relic go back to
                -- the deck; the GUID trace is debug output. The player line
                -- keeps "to deck on carrier <event>", which the s44 / s45
                -- specs read for the event word. S220: `opts.quiet_return` drops
                -- it for an Everlasting Heart carrier, whose own line
                -- (Combat.say_heart_return) is the one line of that defeat.
                if printToAll and not opts.quiet_return then
                    printToAll(
                        tostring(relic_name) .. " returns to deck on carrier " .. event_label .. ".",
                        { 0.6, 0.8, 1 }
                    )
                end
                if Config and Config.DEBUG_BEACONS and printToAll then
                    printToAll(
                        "[Combat] Returning relic "
                            .. tostring(relic_name)
                            .. " (guid="
                            .. tostring(relic_guid)
                            .. ") to deck on carrier "
                            .. event_label
                            .. ".",
                        { 0.6, 0.8, 1 }
                    )
                end
                Bridge.return_relic_to_deck(relic_guid)
            elseif printToAll then
                printToAll(
                    "[Combat] Carrier "
                        .. tostring(unit_id)
                        .. " left play ("
                        .. event_label
                        .. ") with relic "
                        .. tostring(relic_name)
                        .. " but no card GUID recorded — neither the attachment binding "
                        .. "nor relic_card_guid names a card, so the physical relic will "
                        .. "be orphaned. Return it to the deck by hand.",
                    { 1, 0.7, 0.3 }
                )
            end
            -- S92 (RP-10): a desync (class b): the logical relic deck is one
            -- ahead of the physical one on purpose, and nothing names a card.
            if not (relic_guid and relic_guid ~= "") and State.note_attention then
                State.note_attention({
                    source = "Relic return",
                    card = relic_name,
                    class = "desync",
                    believed = "in the relic deck; its card is still under " .. tostring(unit_id) .. "'s card",
                })
            end
        end
    end

    -- 🔴 HUSK FIRST, THEN THE MIRROR (S45, CA-56, ruling R-S45-2). This used to
    -- run the other way round, and the physical move is NOT conditional on the
    -- logical one succeeding — but the logical one can REFUSE.
    -- `Endgame.spawn_husk` returns nil WITHOUT pushing the relic name when
    -- `Placement.spawn_husk_at` finds `State.husk_tray` populated and every husk
    -- in it already in use (it prints "[Engine] Husk spawn aborted…"). On that
    -- arm the old order had already flown the Card into the physical deck, so
    -- the physical deck held a relic the engine list lacked and the two decks
    -- disagreed by ONE CARD FOR THE REST OF THE GAME — every later
    -- `Endgame.draw_from_relic_deck` / `refill_relic_display` reads off by one.
    -- S44 hit it live driving a seeded relic carrier.
    --
    -- ⚠️ The abort is NARROW, which is why the old order survived every test:
    -- an EMPTY tray (`nil` or `{}`, the headless/spec default) does NOT refuse —
    -- it spawns a logical husk with `guid = nil` and pushes the name as usual.
    -- Only "tray populated AND every husk in use" returns nil.
    --
    -- Two arms, and they are deliberately not merged:
    if Endgame and Endgame.spawn_husk then
        -- Real engine. spawn_husk reports its own refusal, so the mirror is
        -- conditional on it. On a refusal the relic Card is left on the table
        -- where the player can see it (at the carrier's dock anchor — see the
        -- beacon comment below) and NEITHER deck moves: a visible, recoverable
        -- one-card mess beats a silent permanent desync.
        --
        -- `effects/legacies.lua`'s Everlasting Heart is the SECOND site of this
        -- shape and it is now gated the same way (legacies.lua ~:1689). It
        -- already had the husk-first ORDER, but it discarded the return value and
        -- mirrored unconditionally — i.e. it still carried CA-56 in full after
        -- this site was fixed. Both are gated as of the S45 fix round; if a third
        -- site ever spawns a husk for a relic, it owes the same gate.
        local husk_id = Endgame.spawn_husk(death_pos, relic_name)
        if husk_id then
            mirror_relic_card_to_deck()
        elseif printToAll then
            -- ⚠️ "THE FORMER DOCK ANCHOR", not "under … 's card", and not "where
            -- … 's card IS". Measured, because the obvious wording is stale by
            -- the time anyone reads it. On the DEFEAT path this runs from
            -- `_after_defeat_window` (combat.lua:1443) BEFORE the standee return
            -- and before `Bridge.move_card_to_discard` flies the unit card off
            -- (:1554-1555): the relic is genuinely under the unit card at print
            -- time and genuinely not a few lines later — the item sweep there
            -- skips relics, so the relic Card is left sitting alone at the dock
            -- anchor on the battlefield. On the three NON-defeat callers the
            -- unit's card has already gone somewhere else, or is about to
            -- (Deadly Bargain's to the banish pile, Decree's and Demanifest's to
            -- the owner's hand) and the anchor slot may already hold the
            -- Spirit's or the replacement's own card. The ANCHOR is the one place
            -- the relic is on all five paths.
            --
            -- 🔴 AND IT MUST NOT SAY "RETURN IT BY HAND". It used to say "Free a
            -- husk (Endgame.remove_husk) and return it by hand", which is wrong
            -- twice over: `Endgame.remove_husk` is not exposed by any chat
            -- command, so it names a lever the audience cannot pull; and a player
            -- who puts this card into the deck box recreates CA-56 EXACTLY —
            -- neither deck moved on this arm, so the physical deck would then
            -- hold a relic `State.relic_deck` lacks, which is the desync this
            -- whole ordering exists to prevent, now player-inflicted and silent.
            -- The recoverable action is to free a husk by CLAIMING a relic off
            -- one (`Endgame.claim_relic` → `Endgame.remove_husk`, from the end
            -- phase's own prompt), after which a defeat can spawn again.
            printToAll(
                "[Combat] Husk spawn aborted — relic "
                    .. tostring(relic_name)
                    .. " (guid="
                    .. tostring(relic_guid)
                    .. ") is left at "
                    .. tostring(unit_id)
                    .. "'s former dock anchor (carrier "
                    .. event_label
                    .. ") and is OUT OF PLAY: it is in no engine list — not the relic deck, not a unit, "
                    .. "not a pile — until a husk is freed. Claim a relic from a husk to free one. "
                    .. "Do NOT move this card by hand: the physical deck would then disagree with the engine.",
                { 1, 0.7, 0.3 }
            )
        end
    else
        -- Headless fallback: no Endgame module in the VM at all. An event has no
        -- return value to condition on, so there is nothing this arm could check
        -- — it fires and mirrors unconditionally, exactly as before S45.
        Events.fire("on_husk_spawn_needed", {
            position = death_pos,
            relic_name = relic_name,
        })
        mirror_relic_card_to_deck()
    end

    return true
end

---S290: the seat that defeats `unit_id` -- the killer unit's owner, else
---(S236, owner's ruling 2026-12-10) the casting seat of the spell whose damage
---took it to 0 when no unit is the killer. Read, never cleared (process_defeat
---clears `_lethal_caster` itself). `no_spell` (a reload settle) skips the spell
---reading, as process_defeat always has.
---@param unit_id string
---@param killer_id string|nil
---@param no_spell boolean|nil
---@return string|nil
function Combat.defeat_killer_owner(unit_id, killer_id, no_spell)
    local killer_owner = killer_id and State.units[killer_id] and State.units[killer_id].owner or nil
    local lethal_peek = Combat._lethal_ctx[unit_id]
    if
        killer_id == nil
        and killer_owner == nil
        and not no_spell
        and type(lethal_peek) == "table"
        and lethal_peek.source == "spell"
    then
        killer_owner = Combat._lethal_caster[unit_id]
    end
    return killer_owner
end

---S290 (December 2026 FAQ p51, DEATH THROES + BACK FOR MORE and IHRENIV +
---LIENA, WHO DREAMS: "does the player with initiative determine which player's
---effect resolves first? A: Yes."): ask the initiative seat `opts.seat`, whose
---effect `opts.own_effect` and the other seat's `opts.other_effect` were both
---triggered by the defeat of `opts.unit_id`, which resolves first. Raised only
---by the two callers that found both effects available (Combat.process_defeat:
---Death Throes + Back for More; Legacies._last_wail_run: Last Wail + Liastrum
---Transmuter), and never for a bot seat (they keep today's order themselves).
---`on_first(seat)` runs exactly once with the seat whose effect goes first: the
---answer when it names `opts.seat`, else -- the other seat, a refused prompt,
---anything else -- the other seat (today's order). The own effect is gated by a
---card in the asking seat's hand, so nothing here is said in the public chat
---(the HUD prompt is the seat's own; the other seat sees the generic wait).
---@param opts table { seat, unit_id, card_name, own_effect, other_effect }
---@param on_first fun(seat: string)
function Combat.ask_defeat_effect_order(opts, on_first)
    local seat = opts.seat
    local other = (seat == "player1") and "player2" or "player1"
    local answered = false
    local function answer(choice)
        if answered then
            return
        end
        answered = true
        -- `~= nil` first: a resolver that returns nothing hands a MoonSharp void to type()
        local pick = choice ~= nil and type(choice) == "table" and choice.player_key or choice
        on_first((pick == seat) and seat or other)
    end
    State.enqueue_decision({
        type = "defeat_effect_order",
        player_key = seat,
        context = {
            unit_id = opts.unit_id,
            card_name = opts.card_name,
            own_effect = opts.own_effect,
            other_effect = opts.other_effect,
            other_player = other,
            default_first = other,
        },
        callback = answer,
        on_refused = function()
            answer(nil)
        end,
    })
end

---S290: is the defeat of `unit` one where Death Throes (the dying unit's, its
---owner's effect) and Back for More (the initiative seat's swift in the
---`enemy_defeated` window) are both available, with the initiative seat the
---Back for More holder? Only then is the order asked (Combat.process_defeat):
---the window must really offer the card (SpellsSwift.offers_reaction: hand,
---echo, a Fallen unit to bring back, the seat's reaction prompts on). When the
---initiative seat owns the Death Throes unit the question would tell it the
---other hand, so it is not asked (today's order; docs/decisions.md, the open
---question). A bot initiative seat keeps today's order.
---@param unit_id string
---@param unit table
---@param window_context table the enemy_defeated window's context
---@return string|nil seat the initiative seat to ask
function Combat.death_throes_back_for_more(unit_id, unit, window_context)
    local seat = State.initiative
    if seat ~= "player1" and seat ~= "player2" then
        return nil
    end
    if unit.owner == seat or (State.bot_picks and State.bot_picks(seat)) then
        return nil
    end
    local ok, lv = pcall(EffectRegistry.has_skill, unit_id, "Death Throes")
    if not ok or not lv or (tonumber(lv) or 0) <= 0 then
        return nil
    end
    if not (SpellsSwift and SpellsSwift.offers_reaction) then
        return nil
    end
    if not SpellsSwift.offers_reaction("Back for More", "enemy_defeated", window_context, seat) then
        return nil
    end
    return seat
end

---Process a unit defeat: remove model, award mastery, handle seeker/relic.
---When on_complete is supplied the defeat is async-capable: an on-defeat handler
---(Death Throes) may open a deferred prompt (a neighbor's Persist / Protection),
---and the rest of the defeat plus the caller's post-defeat logic wait for it to
---resolve. With no on_complete (or when nothing defers) the whole defeat runs
---synchronously — identical to the original 2-arg behavior.
---@param unit_id string The defeated unit
---@param killer_id string|nil The unit that dealt the killing blow
---@param on_complete fun()|nil Called once the defeat (and any deferred on-defeat prompt) fully resolves
---@param opts table|nil `{ reload_settle = true }` -- S68 (D-21 / G36, ruling
---  Q5): the mid-game reload's sweep (flow.lua `_sweep`) finishing a defeat
---  whose first pass HAD STARTED and died with the VM -- only for a unit whose
---  `_defeating` was serialized. A lethal-stage unit (a prompt raised from the
---  on_lethal_damage drain, such as the Last Wail offer, before this function
---  was entered) gets an ORDINARY defeat from the sweep instead. It SKIPS
---  `on_unit_defeated` (fire and continuation drain) and the `enemy_defeated`
---  swift window -- ruling 2: a trigger already raised and lost counts as
---  skipped, never re-asked -- and does not append a second `defeated_allies`
---  entry the interrupted pass already wrote. Everything from
---  `_after_defeat_window` on (mastery, relic/husk, standee, discard, item
---  events, activation teardown, removal, on_complete) runs as normal. The
---  caller clears `unit._defeating` first; the guard below is untouched.
---  `{ successor = { run = fun(unit_id, unit): string|nil } }` -- S209
---  (Triumph Over Weakness): the caller's own successor, seeded FIRST into
---  `in_place` (the async arm only), so it takes the unit's place before any a
---  continuation registers (Convoke Fallen's).
function Combat.process_defeat(unit_id, killer_id, on_complete, opts)
    local reload_settle = type(opts) == "table" and opts.reload_settle == true
    local unit = State.units[unit_id]
    if not unit then
        if on_complete then
            on_complete()
        end
        return
    end

    -- Re-entrancy guard. A cascading on-defeat AoE can re-enter process_defeat
    -- for a unit whose own defeat is still unwinding — it stays in State.units
    -- until _finalize_defeat runs after the AoE drain, so a neighbor's Death
    -- Throes (fixed 3" range, symmetric: a DT-kills-DT pair is always mutual)
    -- re-touches the still-present dying unit. Without this guard the second
    -- entry re-fires on_unit_defeated and the two units re-defeat each other
    -- without bound — a latent stack overflow that the pre-async bare-loop path
    -- shared. The unit is already on its way out, so swallow the re-entry while
    -- still keeping the caller's chain alive.
    -- S266: `_pre_defeat_asking` -- the unit's own on_before_defeat drain is
    -- open (Last Wail: the spirit is acting); a second defeat of it meanwhile
    -- is swallowed, the re-entry after the drain defeats it once.
    if unit._defeating or Combat._heart_asking[unit_id] or Combat._pre_defeat_asking[unit_id] then
        if on_complete then
            on_complete()
        end
        return
    end

    -- S257 (owner, 2026-12-16): a Reaper's Edge kill of an Everlasting Heart
    -- carrier -- the initiative seat chooses which resolves first, BEFORE the
    -- defeat starts (the choice decides the card's pile, which the defeat
    -- event already carries). Only on the async arm (the sync arm has no tail
    -- to suspend, and keeps the Heart) and never on a reload settle. The
    -- defeat is re-entered once with the choice on the unit (`_heart_choice`,
    -- saved). `_defeating` is not set while asking, so a reload that loses the
    -- prompt finds a unit at 0 HP and defeats it again in full (killer unknown:
    -- the Heart). `Combat._heart_asking` guards re-entry while asking.
    if not reload_settle and Combat.heart_reaper_clash(unit, killer_id) then
        if not on_complete then
            unit._heart_choice = "heart"
        else
            Combat._heart_asking[unit_id] = true
            Combat.ask_heart_or_reaper(unit_id, killer_id, function(branch)
                Combat._heart_asking[unit_id] = nil
                local u = State.units[unit_id]
                if u then
                    u._heart_choice = branch
                    u._reaper_by = (State.units[killer_id] or {}).owner
                end
                Combat.process_defeat(unit_id, killer_id, on_complete, opts)
            end)
            return
        end
    end

    -- S266: the on_before_defeat door (Combat.offer_before_defeat) -- Last
    -- Wail's "before removing it from the battlefield", for every defeat on
    -- the async arm. The sync arm (no on_complete) has no tail to wait for a
    -- prompt; a reload settle never re-asks (S68 Q5). Re-entered once the
    -- drain finishes; `_before_defeat_done` stops a second fire and is cleared
    -- below, once `_defeating` takes over.
    if on_complete and not reload_settle then
        local asked = Combat.offer_before_defeat(unit_id, killer_id, function()
            Combat.process_defeat(unit_id, killer_id, on_complete, opts)
        end)
        if asked then
            return
        end
    end
    Combat._before_defeat_done[unit_id] = nil
    unit._defeating = true

    -- S220: Everlasting Heart -- decided once, when the defeat starts (the unit
    -- carried the relic when it was defeated), and kept on the unit: a successor
    -- or Back for More may take the relic before the card moves, and a reload
    -- mid-defeat must give the same answer.
    local heart_return = Combat.heart_returns_to_hand(unit)
    if heart_return then
        unit._heart_return = true
    end

    local owner = unit.owner
    local card_name = unit.card_name
    -- S220: the Heart returns the card to its OWNER's hand. An Entrapped unit
    -- defeated without damage (Price of Devotion's sacrifice: no
    -- on_lethal_damage, so Entrap's restore never ran) still has `owner` =
    -- its controller here; the true owner is the marker.
    local heart_hand_owner = unit._entrapped_true_owner or owner
    -- S257 (owner, 2026-12-16): the mastery goes to the true owner's
    -- opponent -- for a unit defeated while controlled through Entrap the
    -- Mind, the caster; its real owner gets nothing.
    local opponent = (heart_hand_owner == "player1") and "player2" or "player1"

    -- The killer's owner, captured NOW while killer_id still resolves to a
    -- live unit. Card effects that read "whenever YOU defeat an enemy" need
    -- the KILLER's seat, but it is not derivable downstream:
    -- State.units[killer_id] can already be nil by the time an
    -- on_unit_defeated handler runs -- the killer may itself have died in
    -- the same exchange (a mutual Death Throes kill re-enters this function
    -- for the killer and removes it from State.units before this victim's
    -- handlers fire). killer_id is nil for an environmental/terrain death,
    -- in which case killer_owner stays nil -- callers must not throw on that.
    -- S236 (owner's ruling 2026-12-10): a SPELL kill with no unit as the
    -- killer -- the casting seat defeated it (Combat._lethal_caster). Only the
    -- seat: killer_id stays nil, so mastery (always the defeated unit's
    -- opponent), Reaper's Edge and every "this unit defeats" trigger, which
    -- read killer_id, are unchanged. (S290: one reading, Combat.defeat_killer_owner,
    -- which Last Wail's door also asks before the defeat starts.)
    local killer_owner = Combat.defeat_killer_owner(unit_id, killer_id, reload_settle)
    Combat._lethal_caster[unit_id] = nil

    -- Track defeated allies for Death Undone spell
    local already_listed = false
    if reload_settle and State.current_activation and State.current_activation.defeated_allies then
        -- S68 Q5: reload_settle runs only for a unit whose first pass had
        -- started (`_defeating` serialized), and that pass wrote this append
        -- BEFORE the save (it precedes the on_unit_defeated prompt the reload
        -- lost); current_activation is serialized -- so a second entry would
        -- let Death Undone see the same unit twice. A lethal-stage unit takes
        -- the ordinary path and is appended once, here.
        for _, entry in ipairs(State.current_activation.defeated_allies) do
            if type(entry) == "table" and entry.unit_id == unit_id then
                already_listed = true
                break
            end
        end
    end
    -- Reaper's Edge — non-Seeker enemies defeated by the relic bearer are
    -- banished. Reaper's Edge is a relic NAME, not a skill, so the attachment
    -- list (where claim/equip routes write the relic) is the source of truth.
    -- An earlier `EffectRegistry.has_skill(killer_id, "Reaper's Edge")` check
    -- never fired because skills and relics live in disjoint namespaces.
    local banish_unit = false
    local function unit_has_attachment(uid, attachment_name)
        local u = State.units[uid]
        if not u or not u.attachments then
            return false
        end
        for _, att in ipairs(u.attachments) do
            if att == attachment_name then
                return true
            end
        end
        return false
    end
    -- S257: a Heart carrier's card returns to hand unless the initiative seat
    -- chose Reaper's Edge first (`_heart_choice`, Combat.ask_heart_or_reaper);
    -- then it is banished as any Reaper's Edge kill.
    if killer_id and not heart_return and unit_has_attachment(killer_id, "Reaper's Edge") then
        local killed_data = CARD_DB and CARD_DB[card_name]
        if killed_data and killed_data.card_type ~= "seeker" then
            local killer = State.units[killer_id]
            if killer and killer.owner ~= owner then
                banish_unit = true
            end
        end
    elseif unit._heart_choice == "banish" and not heart_return then
        -- the choice was made, the killer is gone since (a reload settle)
        banish_unit = true
        killer_owner = killer_owner or unit._reaper_by
    end

    -- S295 (g112): appended AFTER the Reaper's Edge decision above, so the entry can say the card was banished.
    if State.current_activation and State.current_activation.defeated_allies and not already_listed then
        table.insert(State.current_activation.defeated_allies, {
            unit_id = unit_id,
            card_name = card_name,
            owner = owner,
            -- S220: the card went to its owner's hand (Everlasting Heart), so a
            -- "from the discard pile" effect (Death Undone, Body Harvest) has no
            -- card of this defeat to take.
            to_hand = heart_return or nil,
            -- S295: Reaper's Edge banished it, so likewise no card of this defeat
            -- is in a discard pile (it still WAS defeated: Ravenous Swarm's
            -- Quicken, which reads only the owner, still counts it).
            banished = banish_unit or nil,
        })
    end

    local async_ok = on_complete ~= nil

    -- S77 (Convoke Fallen, effects/convoke.lua -- rulings CF-c / CF-d / CF-f):
    -- SUCCESSORS. An on_unit_defeated continuation may register
    -- `{ run = fun(unit_id, unit): new_unit_id|nil }` here; `_after_defeat_window`
    -- runs them AFTER the mastery award (so the award, unit + kit, is unchanged
    -- -- G19) and BEFORE the relic / discard sweep, the activation teardown and
    -- the removal, while this unit is still in State.units. The first run that
    -- returns a unit id has taken this unit's place; later ones are skipped.
    -- Seeded only on the async arm (only a continuation can register one) and
    -- never on a reload settle (no on_unit_defeated fires there).
    local in_place = (async_ok and not reload_settle) and {} or nil
    -- S209: the caller's successor goes first (opts.successor, above).
    if in_place and type(opts) == "table" and type(opts.successor) == "table" then
        table.insert(in_place, opts.successor)
    end
    -- S132: see defeat_payload below.
    local lethal_context = Combat._lethal_ctx[unit_id]
    Combat._lethal_ctx[unit_id] = nil
    local after_removal = (async_ok and not reload_settle) and {} or nil

    -- Steps 5–15 of the defeat (swift window, mastery, relic/husk, standee
    -- return, card + attachment moves, activation handoff, removal, event
    -- cleanup, engagement) run AFTER any on_unit_defeated handler that opened
    -- a deferred prompt (Death Throes → a neighbor's Persist / Protection) has
    -- fully resolved. They live in this closure so the drain below can gate
    -- them; when nothing defers, _drain calls it inline → identical to the
    -- synchronous 2-arg path. The dying unit stays in State.units throughout
    -- the drain (removal is here, after it), so Death Throes' is_within
    -- measures from its base.
    -- One-shot guard. _finalize_defeat is reached from INSIDE the continuation
    -- drain's pcall (the AoE continuation resolves and chains forward into
    -- _finalize → on_complete). If the caller's on_complete (Events.fire does
    -- not pcall its handlers — on_attack_resolved / on_retaliation_resolved can
    -- throw) or one of _finalize's heavy Bridge/Endgame/HudCompat calls raises,
    -- the drain catches it (pcall at _drain) and re-advances the chain — which
    -- would re-run every non-idempotent side effect here (double mastery /
    -- discard / husk / standee move). Mirror the _run_tail / _finish guards.
    -- S32 Stage B: the enemy_defeated window's continuation resumes HERE, and
    -- the split is what turns that window from a fire-and-forget into a real
    -- prompt. Every statement below used to sit one line after the emitter, so
    -- a swift that suspended on a picker had the whole rest of the defeat run
    -- underneath it: the dying unit removed from State.units, its card
    -- discarded and its relic returned to the deck while Back for More was
    -- still choosing which Fallen unit to bring back.
    --
    -- ITS OWN LATCH, exactly like `_after_pre_window`'s `pipeline_ran`. The
    -- `finalized` flag below guards RE-ENTRY into _finalize_defeat; this one
    -- guards the window's continuation being delivered twice, which is a
    -- different event reachable from a different place (a throw downstream of
    -- check_timing_window is swallowed by a decision drain's pcall, and the
    -- drain then re-advances). Every side effect below is non-idempotent --
    -- mastery, discard, husk, standee return -- so a second run is exactly the
    -- S19 double-side-effect hazard.
    local after_window_ran = false
    local function _after_defeat_window()
        if after_window_ran then
            return
        end
        after_window_ran = true

        -- S121: July 2026 rulebook p16: "When a unit is defeated, the opponent
        -- gains mastery equal to the defeated unit's cost." The unit's cost
        -- ONLY -- the January copy's "+ cost of all equipped attachments" has
        -- no July source (and FAQ p4: "destroying items does not grant
        -- mastery"). One formula: Combat.defeat_mastery.
        local card_data = CARD_DB and CARD_DB[card_name]
        local mastery = Combat.defeat_mastery(card_name)

        -- Award mastery to opponent
        State.players[opponent].mastery = State.players[opponent].mastery + mastery

        -- S77: the successors (see `in_place` above). pcall'd per entry: this
        -- closure runs inside the continuation drain's pcall, and a throw here
        -- would truncate the rest of the defeat (the CA-50 hazard below).
        local replaced_by = nil
        for _, succ in ipairs(in_place or {}) do
            if replaced_by == nil and type(succ) == "table" and type(succ.run) == "function" then
                local ok_run, res = pcall(succ.run, unit_id, unit)
                if ok_run and type(res) == "string" then
                    replaced_by = res
                elseif not ok_run and printToAll then
                    printToAll(
                        "[Combat] " .. tostring(succ.source or "a successor") .. " failed: " .. tostring(res),
                        { 1, 0.4, 0.4 }
                    )
                end
            end
        end

        -- Check if unit is a seeker
        local is_seeker = card_data and card_data.card_type == "seeker"

        -- §11 Losing Relics, whole, now in Combat.lose_relic_on_defeat so the
        -- one other defeat in the engine that never reaches this sweep -- Gift
        -- of Flesh (effects/spells.lua), which fires on_unit_defeated itself --
        -- pays the same penalty, returns the same card and spawns the same
        -- husk. The block moved verbatim: its `has_relic` / `relic_name` /
        -- `relic_index` locals were read by it and by nothing after it, and the
        -- death position is still read INSIDE the relic gate, so a non-carrier
        -- still never touches it.
        --
        -- S77: when a successor now stands on this unit's centre and a relic
        -- it could NOT take is still here, the husk goes BESIDE it -- a husk on
        -- a model's centre makes that model immobile (Decree of Valcaris' S45
        -- BLOCKER-1, the same nudge). Otherwise nil: the read stays inside the
        -- relic gate exactly as before.
        local relic_death_pos = nil
        if replaced_by then
            local holds_relic = false
            for _, att_name in ipairs(unit.attachments or {}) do
                local att_data = CARD_DB and CARD_DB[att_name]
                if att_data and att_data.card_type == "relic" then
                    holds_relic = true
                    break
                end
            end
            local hx, hy, hz = Movement.xyz(unit.position)
            if holds_relic and type(hx) == "number" and type(hz) == "number" then
                relic_death_pos = { hx, hy, hz }
                if Endgame and Endgame.free_husk_position_near then
                    relic_death_pos = Endgame.free_husk_position_near(relic_death_pos, { vacating_unit_id = unit_id })
                end
            end
        end
        Combat.lose_relic_on_defeat(unit_id, unit, relic_death_pos, { quiet_return = heart_return or nil })

        -- Reset the standee's physical HP bar to full before returning it to
        -- the reserve. The RSS_Model script tracks its own state.health.current
        -- (synced during combat via HudCompat.modify_health) but never resets
        -- on death — so the bar would display e.g. 2/12 in the pool and drift
        -- from engine health on the next deployment. Gated on the standee
        -- resolving; legacy tests use placeholder GUIDs with no backing object.
        if unit.guid and unit.max_health then
            local obj = getObjectFromGUID(unit.guid)
            if obj and HudCompat and HudCompat.reset_health then
                -- S220: pcall'd, as the Everlasting Heart's own park was before it
                -- came through here: reset_health is two bare obj.calls, and a
                -- stale-userdata fault must not cost the rest of the defeat (the
                -- standee return, the card move, the removal).
                pcall(HudCompat.reset_health, obj, unit.max_health)
            end
            -- Same reasoning for the "Activated" flag: the model keeps its own
            -- condition state, nothing on the defeat path cleared it, and
            -- ModifyCondition is a delta API — a standee returned to the
            -- reserve still flagged makes the next deployment's
            -- set_activated(true) a no-op-looking overflow.
            if obj and HudCompat and HudCompat.set_activated then
                HudCompat.set_activated(obj, false)
            end
        end

        -- Return the standee to its original unpack position so it can be
        -- re-deployed if the card comes back from the discard pile. Falls
        -- back to the pool bag → destroy when no origin was recorded.
        if Bridge and Bridge.return_standee_to_origin and unit.guid then
            Bridge.return_standee_to_origin(unit.guid)
        else
            local obj = getObjectFromGUID(unit.guid)
            if obj then
                destroyObject(obj)
            end
        end

        -- Move card to discard, seeker zone, or banish (engine list).
        local player = State.players[owner]
        if is_seeker then
            table.insert(player.seeker_zone, card_name)
        elseif banish_unit then
            -- S213: the banish seam (State.banish_cards: the one banish writer, which reports). A defeat that
            -- banishes: Echoing's defeat half has paid already, so its banish half skips a `defeated` event
            -- (ruling 14: 2 once).
            State.banish_cards(killer_owner, owner, card_name, {
                from = "table",
                source = "Reaper's Edge",
                defeated = true,
                unit_id = unit_id,
            })
        elseif heart_return then
            -- S220: Everlasting Heart, the card goes to its owner's hand.
            table.insert(State.players[heart_hand_owner].hand, card_name)
        else
            table.insert(player.discard, card_name)
        end

        -- Record the attachment dock anchor BEFORE the unit card flies off —
        -- attachments are locked at equip time, so they sit at the unit card's
        -- pre-move position. We need to scan that anchor (not the card's
        -- mid-flight position) to find each attachment card by name.
        local attachment_anchor_pos
        if unit.attachments and #unit.attachments > 0 then
            if unit.card_guid and unit.card_guid ~= "" and getObjectFromGUID then
                local unit_card_obj = getObjectFromGUID(unit.card_guid)
                if unit_card_obj then
                    local ok_p, p = pcall(function()
                        return unit_card_obj.getPosition()
                    end)
                    if ok_p and p then
                        attachment_anchor_pos = p
                    end
                end
            end
            if not attachment_anchor_pos then
                attachment_anchor_pos = unit.position
            end
        end

        -- Physically move the bound card object to its destination slot.
        -- Dispatch matches the engine-list branch above so the physical and
        -- logical zones stay in lock-step.
        if Bridge then
            if is_seeker and Bridge.move_card_to_seeker_zone then
                Bridge.move_card_to_seeker_zone(owner, unit.card_guid)
            elseif banish_unit and Bridge.move_card_to_banish then
                Bridge.move_card_to_banish(owner, unit.card_guid)
            elseif heart_return then
                if Bridge.move_card_to_hand and unit.card_guid and unit.card_guid ~= "" then
                    Bridge.move_card_to_hand(heart_hand_owner, unit.card_guid)
                end
            elseif Bridge.move_card_to_discard then
                Bridge.move_card_to_discard(owner, unit.card_guid)
            end
        end
        if heart_return then
            -- S257: named for the true owner, so the award names the caster
            Combat.say_heart_return(heart_hand_owner, card_name, mastery)
        end

        -- Move non-relic attachments to discard (engine state + physical card).
        -- Phase 2H-46 live-TTS fix: previously the engine list updated but the
        -- physical card stayed stranded on the battlefield.
        --
        -- S27 B3: hand the BOUND card GUID to the Bridge as its optional 4th
        -- argument. Without one the Bridge can only scan getAllObjects for a
        -- name match near `attachment_anchor_pos`, and that scan is ambiguous
        -- by construction — a neighbour in the deployed row can carry a
        -- same-named item, and one unit can carry two copies of it (a
        -- Man-at-Arms' second item slot). The GUID is authoritative; the name
        -- scan stays as the fallback for attachments equipped before the
        -- binding existed, which is why the call is still made when unbound.
        --
        -- INDEX BY POSITION, NOT BY CARDS MOVED. `attachment_guids` is dense
        -- and parallel to `attachments`, so `att_index` is the only correct
        -- key. A relic is skipped by this loop but still occupies its slot, so
        -- any "cards moved so far" counter drifts the moment a relic sits
        -- ahead of an item — and would hand that item the relic's GUID, i.e.
        -- fling the relic card into the discard while the relic-return branch
        -- above is separately sending it back to the deck.
        --
        -- S43 / CA-50: SNAPSHOT THE LIST BEFORE THE WALK. Each item now fires
        -- `on_item_destroyed` (below), and a listener is free to touch
        -- `unit.attachments` — Hammerhaft's Heritage is only the mildest case;
        -- anything reacting to the destroy can unequip a neighbouring item.
        -- `ipairs` over a list that shrinks under it STOPS EARLY: a removal at
        -- index 2 while the loop sits on index 1 ends the walk, and the second
        -- item is never discarded at all. The snapshot carries the GUID with
        -- the name because `attachment_guid` is read positionally and those
        -- positions are exactly what a mutation invalidates.
        local att_sweep = {}
        if unit.attachments then
            for att_index, att_name in ipairs(unit.attachments) do
                local att_guid = nil
                if EffectRegistry and EffectRegistry.attachment_guid then
                    att_guid = EffectRegistry.attachment_guid(unit, att_index)
                end
                att_sweep[att_index] = { name = att_name, guid = att_guid }
            end
        end
        -- S92 fix round: the cards this sweep already sent to the discard, so
        -- two unbound same-name items both go (a card mid smooth-move still
        -- reads the anchor and would be found twice).
        local swept = {}
        for _, att in ipairs(att_sweep) do
            local att_name = att.name
            local att_data = CARD_DB and CARD_DB[att_name]
            if not att_data or att_data.card_type ~= "relic" then
                table.insert(player.discard, att_name)
                if Bridge and Bridge.move_attachment_card_to_discard and attachment_anchor_pos then
                    local att_guid = att.guid
                    -- S220: pcall'd, as the Everlasting Heart's own item loop was
                    -- before its carrier came through this sweep: a live-TTS fault
                    -- on one card is a miss (the beacon below), never a throw that
                    -- truncates the rest of the defeat.
                    local call_ok, moved_ok, moved_key = pcall(
                        Bridge.move_attachment_card_to_discard,
                        owner,
                        att_name,
                        attachment_anchor_pos,
                        att_guid,
                        swept
                    )
                    if not call_ok then
                        moved_ok, moved_key = false, nil
                    end
                    if moved_ok and moved_key ~= nil then
                        swept[moved_key] = true
                    end
                    -- WARN ON THE OUTCOME, NOT ON WHAT WAS MERELY
                    -- UNAVAILABLE. An unbound attachment is not an
                    -- incident: the Bridge name-scans the dock and almost
                    -- always finds the card. That is the state of every
                    -- attachment equipped via Barter or Call to Arms —
                    -- both DECK-sourced, so no GUID exists to bind at the
                    -- moment of the equip (effects/spells.lua) — and of
                    -- every attachment in a game already in progress when
                    -- an S27/S28 build is pushed. Warning on `not att_guid`
                    -- therefore spammed BOTH players with developer jargon
                    -- once per attachment per defeat, on a non-event,
                    -- while staying silent on the case that actually
                    -- strands a card: a bound GUID whose object is dead
                    -- AND a scan that finds nothing, which the Bridge
                    -- reports by returning false.
                    --
                    -- S28 A3, comment-only: this list used to name six
                    -- more sources and one of them, "Rummage", has never
                    -- existed anywhere in the repo. The rest have all been
                    -- bound since: Reforge binds after the equip
                    -- (phases.lua, S27 — the resolver passes NO card_guid
                    -- because the dock offset needs the equip to land first;
                    -- since S43 / CA-50 that call is four-argument, but its
                    -- fourth argument is `{ reason = "play" }` and the GUID
                    -- slot is still nil),
                    -- transfer_attachments carries the GUID across the
                    -- unequip/equip pair (registry.lua, S27), Decree of
                    -- Valcaris and Deadly Bargain snapshot {name, guid}
                    -- pairs (effects/spells.lua, S28), and Back for More
                    -- only ever equips RELICS, which this loop skips.
                    if not moved_ok and printToAll then
                        printToAll(
                            "[Combat] "
                                .. tostring(unit_id)
                                .. "'s "
                                .. tostring(att_name)
                                .. " card was not found on the table — it is still wherever it was.",
                            { 1, 0.7, 0.3 }
                        )
                    end
                    -- S92 (RP-10): an implicit desync beacon -- the logical
                    -- discard already lists the item.
                    if not moved_ok and State.note_attention then
                        State.note_attention({
                            source = "Defeat",
                            card = att_name,
                            seat = owner,
                            class = "desync",
                            believed = "in the discard pile; its card was not found at the dock",
                        })
                    end
                end

                -- S43 / CA-50: THE DESTROY EVENT, fired here and nowhere
                -- else on this path. A unit dying with its kit is the most
                -- canonical "an item you own is destroyed" in the game, and
                -- before S43 it emitted nothing: the sweep pushes the name
                -- straight into `player.discard` rather than going through
                -- `EffectRegistry.unequip_attachment`, so Hammerhaft's
                -- Heritage paid zero for it. Deliberately NOT routed
                -- through `unequip_attachment` instead — that primitive
                -- walks positionally to find the GUID we already hold,
                -- un-grants skills off a unit that is about to leave
                -- `State.units` anyway, and runs the Umberland Lantern /
                -- Great Shield arms on a corpse.
                --
                -- 🔴 pcall, PER ITEM. `_finalize_defeat` runs inside the
                -- continuation drain's pcall (~:1643): a throw out of a
                -- listener here does not double-run the sweep, it
                -- TRUNCATES the rest of the defeat — the unit is never
                -- removed from State.units, engagement is never rebuilt —
                -- and the drain then re-advances as if it had finished.
                -- Per item rather than per sweep so one broken listener
                -- cannot cost the NEXT item its event.
                --
                -- S53 / CA-30: reason `defeat`, NOT `destroy`. A `destroy`
                -- pays the opponent the item's cost in mastery, and this
                -- defeat already paid it ~200 lines up (unit + kit, in
                -- `_after_defeat_window`). Hammerhaft still reads it as a
                -- destruction.
                if EffectRegistry and EffectRegistry.fire_item_destroyed then
                    local fire_ok, fire_err =
                        pcall(EffectRegistry.fire_item_destroyed, unit_id, att_name, owner, "defeat")
                    if not fire_ok and printToAll then
                        printToAll(
                            "[Combat] an on_item_destroyed listener failed for "
                                .. tostring(att_name)
                                .. " — "
                                .. tostring(fire_err),
                            { 1, 0.7, 0.3 }
                        )
                    end
                end
            end
        end

        -- If the currently-activating unit just died (e.g. retaliation kill),
        -- tear down the activation so downstream code (attack callback,
        -- _prompt_action) doesn't try to resume a phantom turn. THIS is the site
        -- that defines the shape every registry-bypassing removal copies -- it is
        -- inside `_after_defeat_window`, the local closure declared above, and NOT
        -- in `_finalize_defeat`, which is a separate closure below that reaches
        -- this block only by calling this one. Four comments in the S45 diff said
        -- `Combat._finalize_defeat`; a session that greps for that name finds
        -- nothing. S45 promoted the block to State.end_activation_if_active
        -- (state.lua), where the whole rationale and the four live freezes live.
        State.end_activation_if_active(unit_id, unit)

        -- Remove from State.units
        State.units[unit_id] = nil
        -- S284: remembered for the line an attack it was making prints when its
        -- damage is not dealt (Combat.apply_damage); wording only, not saved.
        Combat._defeated_card[unit_id] = unit.card_name or tostring(unit_id)

        -- Clean up event handlers. S145: July 2026 rulebook p16, a removed
        -- model's "abilities cease to be in effect". Events.off matches an
        -- EXACT source id and a unit's skills are registered as
        -- "<uid>:<skill>" (EffectRegistry.register_unit_skills), so the off
        -- alone removed none of them: the handler table grew by every
        -- defeated unit's handlers and a new unit on a dead unit's uid
        -- inherited its entries (register refuses a known source id). The
        -- bearer's OWN death triggers (Death Throes, Jinx, Martyr's Blessing)
        -- are unaffected: they fired in the on_unit_defeated pass above and
        -- what they queued is closures in the continuation drain, which has
        -- already run (this closure is reached from its end). AFTER the nil,
        -- so _sync_max_health sees no unit and writes no health. pcall'd:
        -- this closure runs inside the continuation drain's pcall, and a
        -- throw would truncate the engagement rebuild and on_complete below.
        if EffectRegistry and EffectRegistry.deregister_unit then
            local dok, derr = pcall(EffectRegistry.deregister_unit, unit_id)
            if not dok and printToAll then
                printToAll(
                    "[Combat] deregistering " .. tostring(unit_id) .. " failed: " .. tostring(derr),
                    { 1, 0.4, 0.4 }
                )
            end
        end
        Events.off(unit_id)

        -- Update engagement
        if Engagement and Engagement.update then
            Engagement.update()
        end

        -- S132: the after-removal thunks (Hit and Run), in order, each pcall'd
        -- and advancing on failure, then the caller's on_complete.
        local ar = after_removal or {}
        local ar_done = false -- one-shot: a throw downstream must not re-run on_complete
        local function _drain_after_removal(i)
            if i > #ar then
                if not ar_done and on_complete then
                    ar_done = true
                    on_complete()
                end
                return
            end
            local aok, aerr = pcall(ar[i], function()
                _drain_after_removal(i + 1)
            end)
            if not aok then
                if printToAll then
                    printToAll(
                        "[after-removal continuation #" .. i .. " failed] " .. tostring(aerr),
                        { r = 1, g = 0.4, b = 0.4 }
                    )
                end
                _drain_after_removal(i + 1)
            end
        end
        _drain_after_removal(1)
    end

    -- Phase 2F-3: enemy_defeated timing window (before unit removal)
    --
    -- 🔴 S32 STAGE B — CONVERTED. This was a BARE two-argument call, so
    -- check_timing_window's §52 guard short-circuited it in every real game and
    -- the window has never once prompted at a table. Its one card, Back for
    -- More, was dead from a seat for that reason and not because of anything in
    -- its own resolver.
    --
    -- DUAL-ARMED ON `async_ok`, the same flag that decides whether the defeat
    -- gets a `continuations` channel, and for the same reason: a 2-arg caller
    -- has no tail to suspend, so a prompt raised here would be answered after
    -- the unit had already been removed. Bare callers therefore keep the EXACT
    -- two-argument call they had -- not a third argument that happens to be
    -- nil, which `select("#", ...)` can tell apart and a spec pins.
    --
    -- ⚠️ THE DYING UNIT STAYS IN `State.units` ACROSS THE PROMPT. Removal is at
    -- the end of _after_defeat_window, which is now on the far side of a player
    -- decision rather than one statement away -- so for as long as the picker is
    -- open the board holds both the dying unit and (once Back for More answers)
    -- a freshly deployed one at the same position. Two coincident standees for
    -- the length of one prompt is the visible cost, and it is deliberate: the
    -- alternative is removing the unit before the window that reads its
    -- position, attachments and card name.
    --
    -- S27 B3 — THIS PAYLOAD DELIBERATELY CARRIES NO CARD GUIDs. `attachments`
    -- is the LIVE table handed over by reference, and its only consumer is the
    -- swift spell "Back for More" (effects/spells_swift.lua,
    -- `_swift_resolvers["back_for_more"]`), which redeploys a Fallen unit from
    -- the discard and takes the dead enemy's relic.
    --
    -- Whoever extends it: do NOT add a raw
    -- `attachment_guids = unit.attachment_guids` here. That field is only
    -- guaranteed dense-and-parallel through registry.lua's file-local
    -- normalizer — raw it may be nil, short or long — and a handler indexing it
    -- directly re-opens the misalignment the dense-list design closed. The
    -- payload already carries `unit_id`, this window fires while the unit is
    -- still in State.units (removal is at the end of _after_defeat_window), and
    -- the accessor takes a unit_id, so the correct read is
    -- `EffectRegistry.attachment_guid(payload.unit_id, i)` — which is exactly
    -- what back_for_more now does.
    --
    -- 🔴 MIND THE ORDER, AND IT IS LOAD-BEARING RATHER THAN INFORMATIONAL: this
    -- fires BEFORE the relic return-to-deck and BEFORE the attachment discard
    -- loop, so a relic read here still names a card sitting on the dead unit's
    -- dock. Back for More TRANSFERS it off `unit.attachments` inside the window,
    -- which is what stops _after_defeat_window from also sending it to the deck
    -- bottom and spawning a husk for a relic that never hit the ground.
    -- S290: the window's context, one shape for both places it opens.
    local function _defeat_window_context()
        return {
            unit_id = unit_id,
            card_name = card_name,
            owner = owner,
            position = unit.position,
            killer_id = killer_id,
            attachments = unit.attachments,
        }
    end
    -- S290 (December 2026 FAQ p51, DEATH THROES + BACK FOR MORE): the window
    -- already opened ahead of on_unit_defeated, because the initiative seat put
    -- its Back for More first; the finalize then does not open it again.
    local window_done = false
    local finalized = false
    local function _finalize_defeat()
        if finalized then
            return
        end
        finalized = true
        -- S68 Q5: a reload settle skips the window (ruling 2: it closes
        -- unanswered) on BOTH arms, async and bare.
        if reload_settle or window_done then
            _after_defeat_window()
            return
        end
        if SpellsSwift and SpellsSwift.check_timing_window then
            local defeat_window_context = _defeat_window_context()
            if async_ok then
                SpellsSwift.check_timing_window("enemy_defeated", defeat_window_context, function()
                    -- The {responded, cancelled} result is dropped deliberately.
                    -- "Cancelled" is a counter-spell concept and no swift in
                    -- this window can undo the defeat by returning it.
                    _after_defeat_window()
                end)
                return
            end
            SpellsSwift.check_timing_window("enemy_defeated", defeat_window_context)
        end

        _after_defeat_window()
    end

    -- S68 Q5: a reload settle fires no on_unit_defeated at all -- no handler
    -- runs, so nothing queues a continuation or raises a trigger prompt -- and
    -- goes straight to the finalize. Only the drain reads the payload; the finalize
    -- reads `banish_unit` (Reaper's Edge) from its own upvalue.
    if reload_settle then
        _finalize_defeat()
        return
    end

    -- Fire the defeat event (Phase 2D: Death Throes etc.). When async, seed a
    -- continuations table so an on-defeat handler (Death Throes) can defer its
    -- AoE through the same drain idiom apply_damage uses — letting a neighbor's
    -- Persist / Protection prompt land before this unit is finalized. Events.fire
    -- passes the table by reference to every handler, so the handler pushes onto
    -- the same table this site drains.
    local defeat_payload = {
        unit_id = unit_id,
        killer_id = killer_id,
        killer_owner = killer_owner,
        owner = owner,
        card_name = card_name,
        banished = banish_unit,
        -- S220: Everlasting Heart -- a defeat whose card goes to its owner's hand.
        returns_to_hand = heart_return or nil,
        -- whose hand (the true owner of an Entrapped unit, else `owner`)
        hand_owner = heart_return and heart_hand_owner or nil,
        continuations = async_ok and {} or nil,
        -- S77: the successor list (nil on the sync arm -- Convoke Fallen reads
        -- that as "this defeat cannot pause for a choice").
        in_place = in_place,
        -- S132: the damage context that took the unit to 0 (nil for a defeat
        -- that no damage write caused, or one an earlier write left behind).
        lethal_context = lethal_context,
        -- S132: `function(done)` thunks run AFTER the unit has left play
        -- (removal, engagement rebuilt) and before the caller's on_complete.
        -- Async arm only. Hit and Run's move for a non-attack defeat.
        after_removal = after_removal,
    }
    local function _fire_and_drain()
        -- S66 (G3, section 14.4): ordered when async (the dying unit's Death
        -- Throes / Jinx against the killer's seat's Call the Fallen, Essence
        -- Binder ...); the sync path has no continuations table and is a plain
        -- fire (recorded follow-on).
        Events.fire_ordered("on_unit_defeated", defeat_payload)

        local continuations = defeat_payload.continuations or {}
        local function _drain(i)
            if i > #continuations then
                _finalize_defeat()
                return
            end
            local ok, err = pcall(continuations[i], function()
                _drain(i + 1)
            end)
            if not ok then
                if printToAll then
                    printToAll(
                        "[on_unit_defeated continuation #" .. i .. " failed] " .. tostring(err),
                        { r = 1, g = 0.4, b = 0.4 }
                    )
                end
                _drain(i + 1)
            end
        end
        _drain(1)
    end

    -- S290 (December 2026 FAQ p51, DEATH THROES + BACK FOR MORE): "the player
    -- with initiative determine[s] which player's effect resolves first". Asked
    -- before the fire, because Death Throes takes its targets when it fires:
    -- Back for More first means the window opens now, its unit is deployed in
    -- the dying unit's place, and Death Throes (fired after it) hits that unit.
    -- The other answer is today's order (fire, drain, then the window). Async
    -- arm only; a reload settle returned above.
    local bfm_seat = async_ok
        and SpellsSwift
        and SpellsSwift.check_timing_window
        and Combat.death_throes_back_for_more(unit_id, unit, _defeat_window_context())
    if not bfm_seat then
        _fire_and_drain()
        return
    end
    Combat.ask_defeat_effect_order({
        seat = bfm_seat,
        unit_id = unit_id,
        card_name = card_name,
        own_effect = "Back for More",
        other_effect = "Death Throes",
    }, function(first)
        if first ~= bfm_seat then
            _fire_and_drain()
            return
        end
        window_done = true
        SpellsSwift.check_timing_window("enemy_defeated", _defeat_window_context(), function()
            _fire_and_drain()
        end)
    end)
end

-- =========================================================
-- Retaliation
-- =========================================================

---S121: a unit's MELEE reach in inches: Config.MELEE_RANGE (1"), or its Reach
---as the printed skill says -- SKILL_DB["Reach"]: level 2 "This unit's melee
---attacks can target enemies within 2 inches.", level 3 "... within 3 inches."
---A Reach with no printed level (a grant without one) keeps Config.REACH_RANGE.
---The ONE reach for a melee attack (validate_attack_geometry) and for a
---retaliation (retaliation_range below).
---@param unit_id string
---@return number
function Combat.melee_reach(unit_id)
    local reach = EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(unit_id, "Reach")
    if not reach then
        return Config.MELEE_RANGE
    end
    if type(reach) == "number" and reach >= 2 then
        return reach
    end
    return Config.REACH_RANGE
end

---The reach a triggered retaliation (Counterattack / Riposte -- templates.lua
---`effect = "retaliate"`) needs, in inches. ONE formula for the queue-time gate
---(templates.lua) and the resolution-time re-check below.
---
---S121: MELEE REACH ONLY. July 2026 rulebook p13: "Retaliation is a melee
---attack that is performed as a reaction to certain actions performed by
---engaged enemies."; RB p27: "Retaliation: A reactive melee attack." The
---January copy's clause letting a ranged defender retaliate at its effective
---RNG (game_rules.md §15 Counterattack) has no July source: the July FAQ p26
---COUNTERATTACK / p30 RIPOSTE entries are only "defeated as the result of a
---hit/graze -> No", "damage was prevented or absorbed -> Yes" and "hit/grazed
---by a ranged attack, does it get to retaliate against a different enemy? A:
---No." So a ranged defender's reach is its melee reach (Combat.melee_reach).
---@param defender_id string
---@return number
function Combat.retaliation_range(defender_id)
    return Combat.melee_reach(defender_id)
end

---S318 (triage7 D15): the roll line's "damage=N" is the damage rolled, POW modifiers and named bonus damage included;
---this says how it differs from the attacker's PRINTED POW for the result -- " (POW 4 + 2 from modifiers)" -- or ""
---when it does not (a natural 1's printed figure is Config.CRIT_GRAZE_DAMAGE). The modifiers are not named (they are
---summed across on_compute_stat handlers). Never throws.
---S403 (planeval15 game 013: "natural 1: 1 + 5 from modifiers" for Focused Blast's "deals 5 extra damage"): `named`,
---the extra damage the caller knows by name ({ { name, amount } }, a skill attack's own extra), is said by name before
---what is left over is called modifiers ("natural 1: 1 + 5 Focused Blast").
---@param attacker_id string
---@param result_type string|nil
---@param damage number|nil
---@param named table|nil
---@return string
function Combat.damage_note(attacker_id, result_type, damage, named)
    local ok, note = pcall(function()
        local u = State.units and State.units[attacker_id]
        local n = tonumber(damage)
        if not (u and n) then
            return ""
        end
        local pow = Combat.parse_pow(u.stats and u.stats.pow)
        -- S321 (triage8 T8-L-E2): the POW the attack USED, not always the attacker's printed one. Graft's lease
        -- replaces it (Combat.stat_lease, as effective_stat reads it); a Spirit Master attack seeds the master's
        -- (the loan is open on the Spirit inside the master's activation).
        local what_pow = "POW "
        local lh, lg = Combat.stat_lease(attacker_id, "pow_hit"), Combat.stat_lease(attacker_id, "pow_graze")
        if lh ~= nil or lg ~= nil then
            pow = { hit = lh or pow.hit, graze = lg or pow.graze }
            what_pow = "Graft's POW "
        else
            local loaned = false
            for _, who in pairs((EffectRegistry and EffectRegistry._open_loans) or {}) do
                loaned = loaned or who == attacker_id
            end
            local act = State.current_activation
            local master = loaned and type(act) == "table" and act.unit_id ~= attacker_id and State.units[act.unit_id]
            if master then
                pow = Combat.parse_pow(master.stats and master.stats.pow)
                what_pow = tostring(master.card_name) .. "'s POW (Spirit Master) "
            end
        end
        local substituted = what_pow ~= "POW "
        local printed
        if result_type == "crit_hit" then
            printed = pow.hit + pow.graze
        elseif result_type == "hit" then
            printed = pow.hit
        elseif result_type == "graze" then
            printed = pow.graze
        elseif result_type == "crit_graze" then
            printed = Config.CRIT_GRAZE_DAMAGE
        else
            return ""
        end
        if not printed then
            return ""
        end
        local what = (result_type == "crit_graze") and "natural 1: " or what_pow
        -- S403: the named extras first, each "+ N <name>"
        local named_w, named_sum = "", 0
        for _, e in ipairs(type(named) == "table" and named or {}) do
            local amt = type(e) == "table" and tonumber(e.amount) or nil
            if amt and amt > 0 and type(e.name) == "string" and e.name ~= "" then
                named_w = named_w .. " + " .. amt .. " " .. e.name
                named_sum = named_sum + amt
            end
        end
        if printed + named_sum == n then
            if named_w ~= "" then
                return " (" .. what .. printed .. named_w .. ")"
            end
            if substituted and result_type ~= "crit_graze" then
                return " (" .. what .. printed .. ")"
            end
            return ""
        end
        local diff = n - printed - named_sum
        if diff > 0 then
            return " (" .. what .. printed .. named_w .. " + " .. diff .. " from modifiers)"
        end
        return " (" .. what .. printed .. named_w .. " - " .. -diff .. " from modifiers)"
    end)
    return (ok and type(note) == "string") and note or ""
end

---S99 F3: the chat line for an attack roll whose pipeline had none (a skill
---attack, Fang of the Damned's free attack). Same shape as the plain attack's
---line (actions.lua) and the retaliation's (below), which keep their own
---prints. Never throws: a missing unit or field prints as text.
---@param attacker_id string
---@param target_id string
---@param result table the Combat.resolve_attack result
---@param label string what kind of attack it was ("skill attack", a relic's name)
---@param damage number|nil the damage about to be applied when it differs from result.damage (a skill's bonus)
---@param named table|nil S403: the extra damage in `damage` by name (Combat.damage_note)
function Combat.announce_attack(attacker_id, target_id, result, label, damage, named)
    if not printToAll or type(result) ~= "table" then
        return
    end
    local attacker = State.units and State.units[attacker_id]
    local target = State.units and State.units[target_id]
    local owner = attacker and attacker.owner
    local color = (owner and State.players[owner] and State.players[owner].color) or owner or "?"
    local tint = { r = 0.85, g = 0.85, b = 0.85 }
    if result.result_type == "crit_hit" then
        tint = { r = 0.3, g = 1, b = 0.3 }
    elseif result.result_type == "hit" then
        tint = { r = 0.6, g = 1, b = 0.6 }
    elseif result.result_type == "graze" then
        tint = { r = 1, g = 0.9, b = 0.5 }
    elseif result.result_type == "crit_graze" then
        tint = { r = 1, g = 0.5, b = 0.5 }
    end
    printToAll(
        string.format(
            "%s %s vs %s (%s) — d20=%s + acc=%s = %s vs def=%s → %s, damage=%s",
            tostring(color),
            tostring((attacker and attacker.card_name) or attacker_id),
            tostring((target and target.card_name) or target_id),
            tostring(label or "attack"),
            tostring(result.die_value),
            tostring(result.acc),
            tostring(result.total),
            tostring(result.def),
            tostring(result.result_type),
            tostring(damage or result.damage)
        ) .. Combat.damage_note(attacker_id, result.result_type, damage or result.damage, named),
        tint
    )
end

---S146 (owner ruling 2026-11-17, R1): the after-the-roll swift offer on EVERY
---attack roll, not only Actions.perform_attack's. July 2026 FAQ p17, BRUTAL
---OUTBURST: "Q: Can I play this card after seeing my attack roll result? A:
---Yes." The ATTACKER's seat ("my attack roll") is offered
---`SpellsSwift.STEP_SWIFTS.after_attack_roll` through the S141 step offer
---(`proactive_swift_window`, step "after_attack_roll"), after the die and
---before the result is scored, so a +3 ACC on the attacker is read by this
---roll's Combat.resolve_attack. The offer's own gates are unchanged (a bot seat,
---Reactions off, nothing castable, no activation, a reaction window or a
---resolving spell: no prompt). Callers: Combat.resolve_retaliation (a
---retaliation / free hit), Actions._resolve_free_attack (Overwatch, the granted
---attacks, the reactive charge, a retaliator's Cleave), the granted-AP attack
---and Fang. The 2 damage may remove either unit: then `gone(reason)` runs
---instead of `proceed`, and the caller ends its attack as a removal does.
---Exactly one of `proceed` / `gone` runs, once.
---@param attacker_id string
---@param target_id string
---@param kind string the attack kind the HUD names ("retaliation", "free hit", ...)
---@param proceed fun()
---@param gone fun(reason: string)
---S292 fix round (A30): the known roll, for the after-roll step's decision context (additive fields; the HUD reads
---none of them): `die_value`, `roll_total` (the die + ACC, the bonus included), `target_def` and `roll_result` (the
---result as it stands before the step: "hit", "crit_graze", ...). Read through Combat.resolve_attack's preview
---(nothing is spent). Fields the preview cannot give are left out.
---@param attacker_id string
---@param target_id string
---@param roll table|nil { attack_type, die_value, acc_bonus? }
---@param into table the context to add the fields to
function Combat.add_roll_facts(attacker_id, target_id, roll, into)
    if type(roll) ~= "table" or tonumber(roll.die_value) == nil or type(into) ~= "table" then
        return
    end
    into.die_value = tonumber(roll.die_value)
    local acc_bonus = tonumber(roll.acc_bonus) or 0
    -- The engine's own resolve_attack, captured at load: a read for a prompt's context is no part of the attack's
    -- flow (a spec that stubs Combat.resolve_attack to count or fault the attack's own resolution is unaffected).
    local ok, r = pcall(
        _resolve_attack_for_facts,
        attacker_id,
        target_id,
        roll.attack_type or "melee",
        into.die_value,
        { preview = true, acc_bonus = (acc_bonus ~= 0) and acc_bonus or nil, retaliation = roll.retaliation }
    )
    if ok and type(r) == "table" then
        into.roll_total = tonumber(r.total)
        into.target_def = tonumber(r.def)
        into.roll_result = r.result_type
    end
end

---@param roll table|nil S292 fix round (A30): { attack_type, die_value, acc_bonus? } -- the known roll, added to the
---step's context (Combat.add_roll_facts)
function Combat.after_roll_offer(attacker_id, target_id, kind, proceed, gone, roll)
    -- The die is rolled: the point of no return (perform_attack's roll-time
    -- clear), before anyone is asked anything.
    if State.clear_undo then
        State.clear_undo()
    end
    local attacker = State.units[attacker_id]
    if not (attacker and SpellsSwift and SpellsSwift.offer_step_swifts and SpellsSwift.STEP_SWIFTS) then
        proceed()
        return
    end
    SpellsSwift.offer_step_swifts({
        step = "after_attack_roll",
        seats = { attacker.owner },
        names = SpellsSwift.STEP_SWIFTS.after_attack_roll,
        unit_id = attacker_id,
        context = (function()
            local c = { attack_kind = kind, target_id = target_id }
            Combat.add_roll_facts(attacker_id, target_id, roll, c)
            return c
        end)(),
    }, function()
        if not State.units[attacker_id] then
            gone("attacker no longer exists")
            return
        end
        if not State.units[target_id] then
            gone("target no longer exists")
            return
        end
        proceed()
    end)
end

---S146: `on_roll` wrapped so the die value it receives has passed
---Combat.after_roll_offer first -- the shape every `Combat.roll_die(owner,
---function(die_value) ... end, opts)` site takes without re-indenting its body.
---@param attacker_id string
---@param target_id string
---@param kind string
---@param on_roll fun(die_value: number)
---@param gone fun(reason: string)
---@return fun(die_value: number)
function Combat.offer_after_roll_then(attacker_id, target_id, kind, on_roll, gone)
    return function(die_value)
        -- S292 fix round (A30): a retaliation / free hit is a melee attack (its only caller).
        Combat.after_roll_offer(attacker_id, target_id, kind, function()
            on_roll(die_value)
        end, gone, { attack_type = "melee", die_value = die_value, retaliation = true })
    end
end

---Resolve a retaliation attack (free melee at 0 AP, cannot chain).
---@param retaliator_id string
---@param target_id string
---@param callback function|nil Called with (result)
---@param kind string|nil "retaliation" (default, for skill-driven Counterattack
---/ Riposte / etc.) or "free_hit" (for engagement-mechanic free hits triggered
---by movement, ranged-attack-while-engaged, or skills with provokes_retaliation).
---The kind drives chat wording ("retaliates vs" vs "free-hits") and the
---die-roll prompt label ("RETALIATION" vs "FREE HIT") so the player can tell
---which mechanic triggered the swing without reading the trigger context.
---
---S52 CA-26 (§6.6: a retaliation "can be forfeited"). Before the die, the
---RETALIATOR's seat is asked through a `retaliation_offer` decision
---(player_key = retaliator.owner, unit_id = retaliator_id, context = {kind,
---retaliator_card, target_card, target_id}). Death Throes on the target is the
---case that makes this matter: killing it splashes the retaliator, so the
---strictly correct play is to decline.
---  * POLARITY: `choice.retaliate == false` OR a bare `false` FORFEITS (R-S52-9:
---    a bot / exec driver declining a yes/no prompt with a boolean must not have
---    its decline inverted into a Death Throes self-splash). ANYTHING ELSE --
---    {retaliate = true}, a bare `true`, nil, a bare string, a table without the
---    field -- SWINGS. Swinging is the default the rules assume, and an auto-
---    resolver that does not know the type (it answers nil) gets it; in
---    practice only one pre-S52 spec example (action_ui_spec's free-hit
---    Knockback) plus the s52 specs reach the offer under a resolver. This is
---    deliberately the OPPOSITE default to `hammerhafts_heritage_draw`, where
---    "no draw" is the conservative one.
---  * FORFEIT terminal = callback(nil), no on_retaliation_resolved, no
---    resolve_attack, no damage -- the same "no retaliation occurred" terminal as
---    the die-refusal on_refused below (read its comment for why no event).
---  * The offer's own on_refused (the prompt could not be rendered) SWINGS,
---    exactly once; `answered` makes the swing/forfeit terminal one-shot.
---  * `Combat._die_override` set -> NO offer, straight to the swing. The lever's
---    contract (Combat.roll_die) is "deterministic tests skip the prompt
---    entirely", and this is the same prompt family; it keeps the no-auto-
---    resolver specs and the in-TTS harness from stalling. Consequence: anything
---    that tests the offer runs WITHOUT the override and answers the die_roll
---    through State.resolve_decision.
---  * The die_roll is raised from INSIDE the offer's callback. That is safe
---    because State.resolve_decision clears the slot before invoking the
---    callback -- the same two-step shape as overwatch -> its attack die.
---  * State.clear_undo() runs BEFORE the offer (R-S50-1): the opponent was asked,
---    so the move is no longer undoable even if they forfeit -- the same ruling
---    as the Overwatch decline in phases.lua.
---  * S125 `opts.no_forfeit = true`: NO offer, straight to the swing -- Feign
---    Opening's retaliation (FAQ July 2026 FEIGN OPENING: "Q: Can a unit forgo
---    its retaliation from this ability? A: No."; RETALIATION: "forgo its
---    retaliation when provoked? A: Yes." -- Feign Opening does not provoke, it
---    orders one).
---@param opts table|nil { no_forfeit = boolean }
function Combat.resolve_retaliation(retaliator_id, target_id, callback, kind, opts)
    local retaliator = State.units[retaliator_id]
    if not retaliator then
        if callback then
            callback(nil)
        end
        return
    end

    kind = kind == "free_hit" and "free_hit" or "retaliation"
    local verb = (kind == "free_hit") and "free-hits" or "retaliates vs"
    local verb_kind = (kind == "free_hit") and "free hit" or "retaliation"

    local target = State.units[target_id]
    local retal_card = retaliator.card_name or retaliator_id
    local tgt_card = (target and target.card_name) or target_id

    -- S292 fix round (ring C, owner 2026-12-24: "follow the texts"): Dreadheart's
    -- Presence -- "During this activation that enemy cannot perform attacks" --
    -- and rules 6.6 call a retaliation "a reactive melee attack". The banned unit
    -- makes no retaliation and no free hit this activation: the "no retaliation
    -- occurred" terminal (callback(nil), no event, no die), said once here.
    if Actions and Actions.attack_banned and Actions.attack_banned(retaliator_id) then
        if printToAll then
            printToAll(
                tostring(retal_card)
                    .. " cannot attack this activation (Dreadheart's Presence) -- no "
                    .. verb_kind
                    .. " against "
                    .. tostring(tgt_card)
                    .. ".",
                { r = 1, g = 0.8, b = 0.6 }
            )
        end
        if callback then
            callback(nil)
        end
        return
    end

    -- S75 F2 (ruling m1): a TRIGGERED retaliation re-checks its reach when it
    -- RESOLVES. It was queued in reach (templates.lua's gate, the same
    -- Combat.retaliation_range), but it resolves after a section 14.4 choice
    -- point (G35): the order the players chose can run a push first (Repelled,
    -- Knockback-style triggers) that takes the provoker out of reach. Then the
    -- retaliation does not happen -- no offer, no die, the "no retaliation
    -- occurred" terminal (callback(nil), no event). Every kind = "retaliation"
    -- caller is a drain of the on_attack_resolved `retaliators` list, so this
    -- covers Counterattack, Riposte and every other `effect = "retaliate"`
    -- skill. The engagement free hits (kind "free_hit") resolve immediately
    -- and are NOT re-checked.
    if
        kind == "retaliation"
        and target
        and not Movement.is_within(target_id, retaliator_id, Combat.retaliation_range(retaliator_id))
    then
        if printToAll then
            printToAll(
                string.format(
                    '%s cannot retaliate: %s is out of reach now (%s") -- the retaliation does not happen',
                    tostring(retal_card),
                    tostring(tgt_card),
                    tostring(Combat.retaliation_range(retaliator_id))
                ),
                { r = 1, g = 0.8, b = 0.6 }
            )
        end
        if callback then
            callback(nil)
        end
        return
    end

    -- R-S50-1: a free hit / retaliation is a die roll the opponent makes, so a
    -- move that drew one is never undoable -- even one prevented to 0 damage.
    State.clear_undo()
    -- S160 (round 13, review10a T2): a retaliation and a free hit are attacks
    -- ("A reactive melee attack", game_rules.md 6.6; the Retaliation Sequence
    -- "3. Perform melee attack against the provoking unit"), so the three attack
    -- reaction windows open for them as for an attack action: `attack_declared`
    -- (Rush of Salvation; Shifting Winds is ranged-only), `after_attack_roll`
    -- (Brewing Fate, Fortune's Favor) and
    -- `hit_scored` (Disembody). Overrides R-5's "retaliation rolls open no
    -- window" (deferred_interactions.md). Through Actions' helpers; without
    -- Actions loaded (a combat-only spec) the pre-S160 path runs.
    --
    -- S257 (owner, 2026-12-16: "any attack is an attack regardless if its
    -- granted"): the DECLARED window (Rush of Salvation, Shifting Winds) opens
    -- for both kinds, the engagement free hit included. Overrides delegated
    -- ruling 30's free-hit exclusion.
    local absorber_id = nil
    local function _declared_then(go)
        if not (Actions and Actions.attack_declared_then) then
            go()
            return
        end
        Actions.attack_declared_then(retaliator_id, target_id, "melee", function(tid, abs)
            if not State.units[retaliator_id] or not State.units[tid] then
                if callback then
                    callback(nil)
                end
                return
            end
            target_id = tid
            absorber_id = abs
            go()
        end)
    end
    ---The roll callback: the windows (S160), else S146's offer alone.
    local function _roll_cb(on_roll, gone)
        if Actions and Actions.roll_windows_then then
            return Actions.roll_windows_then(retaliator_id, target_id, "melee", verb_kind, on_roll, gone)
        end
        return Combat.offer_after_roll_then(retaliator_id, target_id, verb_kind, function(die_value)
            on_roll(die_value, 0)
        end, gone)
    end
    local function _swing_declared()
        -- S76: Penance -- a retaliation / free hit is an attack the retaliator
        -- performs (PN-4); offered after the Retaliate / Forfeit answer,
        -- immediately before the d20 (PN-1).
        Combat.offer_penance(retaliator_id, target_id, "melee", function()
            -- S146 R1: Brutal Outburst after the retaliation's roll (the
            -- retaliator's seat), before it is scored. Removed by it: the "no
            -- retaliation occurred" terminal, callback(nil).
            Combat.roll_die(
                retaliator.owner,
                _roll_cb(function(die_value, acc_bonus)
                    -- S77 F1 (ruling BC-a): marked, so "while performing a charge"
                    -- effects (Brutal Charge) leave a charger's retaliation alone.
                    local result = Combat.resolve_attack(
                        retaliator_id,
                        target_id,
                        "melee",
                        die_value,
                        -- S190 (fix round): `free_hit` marks the engagement kind for a reader of
                        -- the scored attack (the agent view's roll line); the attack reads neither
                        {
                            retaliation = true,
                            free_hit = (kind == "free_hit") or nil,
                            acc_bonus = (acc_bonus ~= 0) and acc_bonus or nil,
                        }
                    )

                    if printToAll then
                        local color = (State.players[retaliator.owner] and State.players[retaliator.owner].color)
                            or retaliator.owner
                        printToAll(
                            string.format(
                                "%s %s %s %s — d20=%s + acc=%s = %s vs def=%s → %s, damage=%s",
                                color,
                                tostring(retal_card),
                                verb,
                                tostring(tgt_card),
                                tostring(result.die_value),
                                tostring(result.acc),
                                tostring(result.total),
                                tostring(result.def),
                                tostring(result.result_type),
                                tostring(result.damage)
                            )
                                .. Combat.damage_note(retaliator_id, result.result_type, result.damage),
                            { r = 1, g = 0.8, b = 0.6 }
                        )
                    end

                    -- Async damage so absorb-prompt continuations (Vexillum / Protection)
                    -- resolve before defeat check + on_retaliation_resolved.
                    local function _post_retal()
                        local target_was_defeated = false

                        -- The post-defeat tail: fire on_retaliation_resolved + the resume
                        -- callback exactly once, after running the retaliation-Cleave drain
                        -- on a kill. Guarded twice (tail_ran here, finished in _finish) so it
                        -- never double-fires whether the defeat resolved synchronously, the
                        -- process_defeat threw, or the defeat suspended on a deferred prompt
                        -- (a Death-Throes target opening a neighbor's Persist) and resumed
                        -- later. Run from process_defeat's on_complete so it always waits for
                        -- the full defeat — including any AoE survive-prompt — to resolve.
                        local tail_ran = false
                        local function _run_tail()
                            if tail_ran then
                                return
                            end
                            tail_ran = true

                            local finished = false
                            local function _finish()
                                if finished then
                                    return
                                end
                                finished = true
                                Events.fire("on_retaliation_resolved", {
                                    retaliator_id = retaliator_id,
                                    target_id = target_id,
                                    result = result,
                                })
                                -- S75 F2: the narrow outcome event, marked (Mockery
                                -- reads it; Repelled never pushes on it).
                                Combat.fire_attack_outcome(retaliator_id, target_id, "melee", result, true)
                                if callback then
                                    pcall(callback, result)
                                end
                            end

                            -- TODO 8: Cleave fires on a retaliation KILL too, not just on the
                            -- bearer's own-activation attack (resolve_retaliation never fires
                            -- on_attack_resolved, so the own-activation handler is unreachable
                            -- here). Detect Cleave specifically and run a non-active drain — a
                            -- broad on_attack_resolved re-fire from the retaliation path would
                            -- double-fire defender skills and risk recursion. Both retaliation
                            -- kinds ("retaliation" and engagement "free_hit") qualify.
                            local should_cleave = EffectRegistry
                                and EffectRegistry.has_skill(retaliator_id, "Cleave")
                                and State.units[retaliator_id]
                                and Phases
                                and Phases._drain_retaliation_cleave
                            if should_cleave and target_was_defeated then
                                local ok = pcall(Phases._drain_retaliation_cleave, retaliator_id, _finish)
                                if not ok then
                                    -- Never strand the chain: finalize even if the drain throws.
                                    _finish()
                                end
                            else
                                _finish()
                            end
                        end

                        if Combat.check_defeat(target_id) then
                            target_was_defeated = true
                            -- Defense in depth: Events.fire (lua/events.lua) does not pcall
                            -- handlers, and process_defeat itself does heavy TTS work
                            -- (Bridge.return_relic_to_deck, Endgame.spawn_husk,
                            -- HudCompat.reset_health, Bridge.return_standee_to_origin,
                            -- Bridge.move_card_to_*). A throw from any of those bubbles up
                            -- and silently strands this retaliation callback — the bearer
                            -- looks dead in chat but the post-hit drain in perform_attack
                            -- never reaches Phases._action_after_activation, so the next
                            -- player's activation prompt never fires. Live freeze reported
                            -- 2026-05-16 (Knight of Astaris carrying Reaper's Edge killed
                            -- by Warfront Commander Counterattack).
                            --
                            -- Async process_defeat: a Death-Throes target dying on a
                            -- retaliation kill can open a neighbor's Persist prompt, so the
                            -- Cleave tail must wait. Pass _run_tail as on_complete — it runs
                            -- after the defeat (and any deferred prompt) fully resolves. Keep
                            -- the pcall + force-clean for the throw case so the just-killed
                            -- target (State.units[target_id]=nil) can never be re-offered to
                            -- the Cleave drain and the chain never strands.
                            local ok = pcall(Combat.process_defeat, target_id, retaliator_id, _run_tail)
                            if not ok then
                                if State.units and State.units[target_id] then
                                    local u = State.units[target_id]
                                    -- S45: the shared teardown (state.lua). Its own `and unit`
                                    -- guard replaces the inline `and u` -- and, deliberately,
                                    -- does NOT reproduce the `and State.activation_order`
                                    -- that used to be hoisted in here beside it: that hoist
                                    -- meant a nil activation_order left the slot set, i.e.
                                    -- the very freeze this force-clean exists to prevent.
                                    State.end_activation_if_active(target_id, u)
                                    State.units[target_id] = nil
                                    -- S145: RB p16 "abilities cease to be in
                                    -- effect" -- the defeat's own deregister
                                    -- (_after_defeat_window), which the throw may
                                    -- not have reached. Idempotent.
                                    if EffectRegistry and EffectRegistry.deregister_unit then
                                        pcall(EffectRegistry.deregister_unit, target_id)
                                    end
                                    if Events and Events.off then
                                        Events.off(target_id)
                                    end
                                end
                                _run_tail()
                            end
                        else
                            _run_tail()
                        end
                    end

                    -- Phase 2H-50 §60 follow-up: fire the pre-damage event so
                    -- on-hit effects that must resolve BEFORE damage (Knockback,
                    -- per game_rules.md:522) also trigger on retaliations and
                    -- free-hits — not just on a unit's own attack actions. Mirrors
                    -- the continuations-drain pattern in actions.lua _fire_pre_damage.
                    local function _pre_damage_then_damage()
                        local pre_event = {
                            attacker_id = retaliator_id,
                            target_id = target_id,
                            attack_type = "melee",
                            result = result,
                            retaliation = true,
                            free_hit = (kind == "free_hit"),
                            continuations = {},
                        }
                        Events.fire("on_attack_hit_pre_damage", pre_event)
                        local conts = pre_event.continuations or {}
                        local function drain(i)
                            if i > #conts then
                                local dmg_ctx = {
                                    source = "attack",
                                    source_unit_id = retaliator_id,
                                    -- S132: `retaliation` -- no on_attack_resolved follows a
                                    -- retaliation, so Hit and Run offers its kill at removal.
                                    -- S261: + attack_type, for Caldera's Fist's recount of a destroyed
                                    -- item's bonus (FAQ p25). Every retaliation and free hit resolves as
                                    -- a melee attack (the resolve_attack call above), Counterattack and
                                    -- Riposte included.
                                    source_context = {
                                        attack_result = result.result_type,
                                        attack = result,
                                        attack_type = "melee",
                                        retaliation = true,
                                    },
                                }
                                -- S160: a Rush of Salvation absorber takes the damage.
                                if absorber_id and Actions and Actions.apply_attack_damage then
                                    Actions.apply_attack_damage(
                                        retaliator_id,
                                        target_id,
                                        absorber_id,
                                        result,
                                        dmg_ctx,
                                        function()
                                            _post_retal()
                                        end
                                    )
                                else
                                    Combat.apply_damage(target_id, result.damage, dmg_ctx, _post_retal)
                                end
                                return
                            end
                            local ok, err = pcall(conts[i], function()
                                drain(i + 1)
                            end)
                            if not ok then
                                if printToAll then
                                    printToAll(
                                        "[on_attack_hit_pre_damage continuation #"
                                            .. i
                                            .. " failed in retaliation] "
                                            .. tostring(err),
                                        { r = 1, g = 0.4, b = 0.4 }
                                    )
                                end
                                drain(i + 1)
                            end
                        end
                        drain(1)
                    end
                    -- S160 (T2): the `hit_scored` window (Disembody: "As a hit is
                    -- scored against an ally"), before the pre-damage step.
                    if Actions and Actions.hit_scored_then then
                        Actions.hit_scored_then(
                            retaliator_id,
                            target_id,
                            "melee",
                            result,
                            { retaliation = true },
                            _pre_damage_then_damage
                        )
                    else
                        _pre_damage_then_damage()
                    end
                end, function()
                    if callback then
                        callback(nil)
                    end
                end),
                {
                    reason = kind,
                    attacker_card = retal_card,
                    target_card = tgt_card,
                    -- S24 Stage 2: `callback` is this function's only terminal on the
                    -- rolled path -- reachable solely via _post_retal -> _run_tail ->
                    -- _finish, all of which live inside the die callback above. Every
                    -- caller uses it to advance a sequential retaliation drain
                    -- (actions.lua:564 / :774 / :1246 / :1665, phases.lua:915,
                    -- effects/skills.lua:1500 / :1606), so a refusal with no on_refused
                    -- froze the whole chain silently (G1).
                    --
                    -- This deliberately does NOT route through _run_tail / _finish, and
                    -- does not fire on_retaliation_resolved. Checked, both parts:
                    --   * _run_tail's only extra work is the retaliation-Cleave drain,
                    --     gated on `target_was_defeated`. No roll happened here, so no
                    --     damage and no defeat -- the gate is false and _run_tail reduces
                    --     to _finish. Nothing is skipped.
                    --   * _finish would fire on_retaliation_resolved with `result = nil`
                    --     (there is no resolve_attack result on this path) -- announcing
                    --     a swing that never happened, to handlers Events.fire does not
                    --     pcall. The function's own "retaliator no longer exists"
                    --     early-out (:1119-1124) already establishes the terminal for
                    --     "no retaliation occurred": callback(nil), no event. This
                    --     matches it. Every caller ignores the result argument.
                    on_refused = function()
                        if printToAll then
                            printToAll(
                                "[Engine] "
                                    .. ((kind == "free_hit") and "Free hit" or "Retaliation")
                                    .. ": die roll could not be prompted — "
                                    .. tostring(retal_card)
                                    .. " does not swing at "
                                    .. tostring(tgt_card)
                                    .. ".",
                                { r = 1, g = 0.7, b = 0.4 }
                            )
                        end
                        if callback then
                            callback(nil)
                        end
                    end,
                }
            )
        end, function()
            -- S76 PN-3: the retaliator's own Penance defeated it -- it never
            -- swings. The "no retaliation occurred" terminal: callback(nil),
            -- no event (the forfeit / die-refusal shape above).
            if callback then
                callback(nil)
            end
        end)
    end
    local function _swing()
        _declared_then(_swing_declared)
    end

    -- Test lever: Combat._die_override skips the offer too (see doc block).
    -- S125: so does a retaliation that cannot be forgone (Feign Opening).
    if Combat._die_override or (type(opts) == "table" and opts.no_forfeit == true) then
        _swing()
        return
    end

    local answered = false
    State.set_pending_decision({
        type = "retaliation_offer",
        player_key = retaliator.owner,
        unit_id = retaliator_id,
        context = {
            kind = kind,
            retaliator_card = retal_card,
            target_card = tgt_card,
            target_id = target_id,
        },
        callback = function(choice)
            if answered then
                return
            end
            answered = true
            -- Polarity: ONLY a bare `false` or `retaliate == false` forfeits.
            if choice == false or (type(choice) == "table" and choice.retaliate == false) then
                if printToAll then
                    local color = (State.players[retaliator.owner] and State.players[retaliator.owner].color)
                        or retaliator.owner
                    printToAll(
                        string.format(
                            "%s %s forfeits the %s on %s",
                            tostring(color),
                            tostring(retal_card),
                            (kind == "free_hit") and "free hit" or "retaliation",
                            tostring(tgt_card)
                        ),
                        { r = 1, g = 0.8, b = 0.6 }
                    )
                end
                -- The "no retaliation occurred" terminal: callback(nil), no
                -- event -- the same as the die-refusal on_refused above.
                if callback then
                    callback(nil)
                end
                return
            end
            _swing()
        end,
        -- The offer could not be shown: swing, as the rules default.
        on_refused = function()
            if answered then
                return
            end
            answered = true
            _swing()
        end,
    })
end

-- =========================================================
-- Reset (for testing)
-- =========================================================

function Combat.reset()
    Combat._die_override = nil
    Combat._die_override_persist = false
    Combat._lethal_ctx = {} -- S132
    Combat._lethal_caster = {} -- S236
    -- S34 fix round [4]: a leftover physical-roll waiter is a live callback
    -- into a dead flow -- it must not survive into the next scenario.
    Combat._roll_waiters = {}
    -- S193 review R-S2: settles in flight belong to the old scenario.
    Combat._settle_gen = {}
    Combat._settle_live = {}
    -- S76: a held Penance amount belongs to one attack in one scenario.
    Combat._penance = {}
    -- S257: a Heart / Reaper's Edge choice in flight belongs to one scenario.
    Combat._heart_asking = {}
    -- S266: an on_before_defeat drain in flight belongs to one scenario.
    Combat._pre_defeat_asking = {}
    Combat._before_defeat_done = {}
    -- S284: the defeated units' card names (the fallen-attacker line's wording).
    Combat._defeated_card = {}
end
