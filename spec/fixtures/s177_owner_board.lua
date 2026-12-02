-- S177: the owner's live game of 2026-11-22 at 22:07 (round 3, action phase), REDUCED to what
-- spec/s177_owner_game_faults_spec.lua reads. Blue = the bot (level key `hard`, Thundersteps + Storm's Eye),
-- Red = the owner (Sigrith + Andravon). Inches (1 TTS unit = 1"), 1-2 decimals.
-- The decisions it reproduces (each case moves only the units it names):
--   * the own relic carriers posted at the back: Boneclaw Raider (Everlasting Heart) z 11.1, Muq'Tovor (Helm of
--     Wrath) z 12.9 -- F1;
--   * Thundersteps in contact with the Armored Revenant beside the Red block (two Crossbowmen, the Valcarist
--     Priest, the Warfront Commander with Ring of Time) -- F2, F5;
--   * Primal Totem (Pray, Rally) 4.5" from the Cabra Mauler: Pray ahead of a unit that can charge -- F3; its
--     Rally ring is where the returning Seeker lands -- F6.
-- Hands: Red none, Blue one Adrenaline Rush (the menus lead with it; without it the Seeker's and the carriers'
-- menus change). Decks are not read.
-- Terrain: only the tall regions of the five pieces that decide a case (a piece left out flips the case named):
--   piece 0 Astarian Pathways by the Revenant  -- F2b (the walk out of reach), F3b (the boxed-in Seeker's lines)
--   piece 1 Noxious Fleshgardens at (-6, 6)    -- F1c (Muq'Tovor's way forward)
--   piece 2 Astarian Pathways under Red        -- F1b, F1c, F4b (the old placement's blocked lines), F6a
--   piece 3 Noxious Fleshgardens at (8, 8)     -- F1b (the Raider's walk)
--   piece 6 Noxious Fleshgardens at (1, 13)    -- F1b (the Raider's walk)
-- luacheck: no max line length
-- (one unit / one polygon per line: kept as written, not expanded by the formatter)
-- stylua: ignore
return {
    round = 3,
    legacies = { player1 = "Andravon", player2 = "Storm's Eye" },
    deployment_zone = { player1 = 3, player2 = 2 },
    players = {
        player1 = { color = "Red", mastery = 20, echo = 13, seeker = "Sigrith Andravos", legacy = "Andravon", hand = {  } },
        player2 = { color = "Blue", mastery = 20, echo = 5, seeker = "Thundersteps", legacy = "Storm's Eye", hand = { "Adrenaline Rush" } },
    },
    -- id, card, owner, x, z, health / max, exhausted at 22:07, deployed this round, relic or item carried,
    -- the printed stats, the live skills { name, level [, granted_by, granted_type, condition] }
    units = {
        { id = "deployed_armored_revenant_6", card = "Armored Revenant", owner = "player1", x = -0.1, z = -4.01, hp = 12, max_hp = 12, exhausted = true, deployed = false, carries = { "Great Shield" },
          stats = { acc = 2, def = 12, hp = 12, pow = "4/2", rng = 0, spd = 5 },
          skills = { { "Cleave", 1 }, { "Counterattack", 1 }, { "Shield Wall", 1, "deployed_armored_revenant_6:att:Great Shield:Shield Wall", "attachment" }, { "Defense", 1, "deployed_armored_revenant_6:att:Great Shield:Defense", "attachment" } } },
        { id = "deployed_boneclaw_raider_5", card = "Boneclaw Raider", owner = "player2", x = 1.88, z = 11.06, hp = 17, max_hp = 17, exhausted = false, deployed = false, carries = { "Everlasting Heart" },
          stats = { acc = 2, def = 12, hp = 12, pow = "4/2", rng = 0, spd = 6 },
          skills = { { "Dash", 1 }, { "Nimble", 1 }, { "Regeneration", 3, "deployed_boneclaw_raider_5:att:Everlasting Heart:Regeneration", "relic" }, { "Max Health", 5, "deployed_boneclaw_raider_5:att:Everlasting Heart:Max Health", "relic" } } },
        { id = "deployed_cabra_mauler_10", card = "Cabra Mauler", owner = "player2", x = -2.21, z = 2.14, hp = 12, max_hp = 12, exhausted = false, deployed = true, carries = {  },
          stats = { acc = 3, def = 11, hp = 12, pow = "3/2", rng = 0, spd = 6 },
          skills = { { "Knockback", 4 }, { "Wild Strike", 1 } } },
        { id = "deployed_citadel_crossbowman_7", card = "Citadel Crossbowman", owner = "player1", x = -7.75, z = -3.66, hp = 8, max_hp = 8, exhausted = true, deployed = true, carries = {  },
          stats = { acc = 3, def = 11, hp = 8, pow = "3/1", rng = 8, spd = 6 },
          skills = { { "Ranged Expert", 2 }, { "Reload", 1 } } },
        { id = "deployed_citadel_crossbowman_8", card = "Citadel Crossbowman", owner = "player1", x = -6.19, z = -6.38, hp = 8, max_hp = 8, exhausted = true, deployed = true, carries = {  },
          stats = { acc = 3, def = 11, hp = 8, pow = "3/1", rng = 8, spd = 6 },
          skills = { { "Ranged Expert", 2 }, { "Reload", 1 } } },
        { id = "deployed_muq'tovor,_bodybreaker_3", card = "Muq'Tovor, Bodybreaker", owner = "player2", x = 4.68, z = 12.89, hp = 15, max_hp = 18, exhausted = true, deployed = false, carries = { "Helm of Wrath" },
          stats = { acc = 4, def = 12, hp = 18, pow = "5/3", rng = 0, spd = 6 },
          skills = { { "Regeneration", 3 }, { "Rend", 5 }, { "Berserk", 2, "deployed_muq'tovor,_bodybreaker_3:att:Helm of Wrath:Berserk", "relic" }, { "Resistance", 2, "deployed_muq'tovor,_bodybreaker_3:att:Helm of Wrath:Resistance", "relic", "own_half_hp" } } },
        { id = "deployed_primal_totem_9", card = "Primal Totem", owner = "player2", x = -4.1, z = -1.97, hp = 8, max_hp = 8, exhausted = true, deployed = true, carries = {  },
          stats = { acc = 0, def = 8, hp = 8, pow = "0/0", rng = 0 },
          skills = { { "Clumsy", 1 }, { "Inspire", 1 }, { "Pray", 3 }, { "Rally", 1 } } },
        { id = "deployed_thundersteps_4", card = "Thundersteps", owner = "player2", x = 2.31, z = -3.52, hp = 14, max_hp = 20, exhausted = true, deployed = false, carries = {  },
          stats = { acc = 5, def = 12, hp = 20, pow = "7/3", rng = 0, spd = 6 },
          skills = { { "Berserk", 2 }, { "Cleave", 1 }, { "Devastate", 3 } } },
        { id = "deployed_valcarist_priest_1", card = "Valcarist Priest", owner = "player1", x = -6.51, z = -3.66, hp = 8, max_hp = 8, exhausted = false, deployed = false, carries = { "Martyr's Vexillum" },
          stats = { acc = 1, def = 11, hp = 8, pow = "3/1", rng = 6, spd = 6 },
          skills = { { "Heal", 2 }, { "Pray", 3 }, { "Regeneration", 2, "deployed_valcarist_priest_1:att:Martyr's Vexillum:Regeneration", "relic" } } },
        { id = "deployed_warfront_commander_2", card = "Warfront Commander", owner = "player1", x = -5.29, z = -5.03, hp = 12, max_hp = 12, exhausted = false, deployed = false, carries = { "Ring of Time" },
          stats = { acc = 2, def = 13, hp = 12, pow = "4/2", rng = 0, spd = 6 },
          skills = { { "Battle Cry", 1 }, { "Inspire", 2 }, { "Spell Recall", 1, "deployed_warfront_commander_2:att:Ring of Time:Spell Recall", "relic" } } },
    },
    -- TERRAIN: name, guid, centre, skills, outline (the footprint), the tall regions { kind, polygon }
    terrain = {
        { -- piece 0
            name = "Astarian Pathways", guid = "9f377f", x = 3.63, z = -6.15,
            skills = { { "Boosting", 1 } },
            outline = { { -0.46, -7.86 }, { 0.29, -9.11 }, { 0.54, -9.36 }, { 2.04, -10.11 }, { 2.54, -10.11 }, { 4.29, -9.61 }, { 5.54, -8.86 }, { 7.04, -7.86 }, { 7.54, -7.36 }, { 7.79, -5.61 }, { 7.79, -5.11 }, { 7.29, -3.61 }, { 6.29, -2.61 }, { 5.04, -1.86 }, { 4.29, -1.86 }, { 3.29, -2.11 }, { 2.79, -2.36 }, { 1.54, -3.11 }, { 0.79, -3.86 }, { -0.46, -5.36 } },
            regions = {
                { "tall", { { 4.98, -5.73 }, { 7.25, -3.58 }, { 6.28, -2.58 }, { 5.8, -2.53 }, { 3.76, -4.58 }, { 4.99, -5.72 } } },
                { "tall", { { 3.15, -7.55 }, { 1.97, -6.37 }, { -0.11, -8.48 }, { 0.56, -9.29 }, { 0.89, -9.58 }, { 1.17, -9.57 }, { 3.16, -7.55 } } },
            },
        },
        { -- piece 1
            name = "Noxious Fleshgardens", guid = "d1650a", x = -6, z = 6,
            skills = { { "Hazardous", 3 } },
            outline = { { -10.89, 4.95 }, { -10.64, 4.45 }, { -9.89, 3.95 }, { -6.89, 2.45 }, { -5.14, 2.45 }, { -2.39, 3.7 }, { -1.89, 3.95 }, { -1.39, 4.7 }, { -1.39, 6.2 }, { -1.64, 7.2 }, { -1.89, 7.45 }, { -5.39, 9.7 }, { -6.89, 9.7 }, { -8.14, 8.95 }, { -10.64, 7.2 }, { -10.89, 6.2 } },
            regions = {
                { "tall", { { -9.2, 7.73 }, { -7.19, 5.68 }, { -8.52, 4.62 }, { -7.31, 4.04 }, { -7.32, 3.62 }, { -7.89, 3.39 }, { -10.07, 4.3 }, { -10.67, 5.11 }, { -10.64, 6.11 }, { -10.29, 7.17 }, { -9.67, 7.61 }, { -9.2, 7.74 } } },
                { "tall", { { -6.02, 9.59 }, { -3.95, 8.19 }, { -4.05, 7.47 }, { -4.9, 7.32 }, { -6.19, 8.14 }, { -6.84, 9.01 }, { -6.29, 9.6 }, { -6.04, 9.6 } } },
                { "tall", { { -1.24, 5.33 }, { -2.06, 4.03 }, { -3.2, 3.75 }, { -3.35, 4.32 }, { -3.41, 4.74 }, { -2.93, 5.18 }, { -2.08, 5.87 }, { -1.53, 5.99 }, { -1.23, 5.34 } } },
            },
        },
        { -- piece 2
            name = "Astarian Pathways", guid = "33a2e6", x = -7.04, z = -4.03,
            skills = { { "Boosting", 1 } },
            outline = { { -10.14, -4.9 }, { -7.39, -6.65 }, { -4.64, -6.65 }, { -3.64, -5.4 }, { -3.64, -3.15 }, { -5.39, -1.65 }, { -8.14, -1.4 }, { -9.14, -1.4 }, { -9.64, -1.65 }, { -10.14, -2.15 } },
            regions = {
                { "tall", { { -4.37, -3.45 }, { -4.16, -2.91 }, { -4.5, -2.65 }, { -4.76, -2.55 }, { -4.98, -3.23 }, { -4.38, -3.46 } } },
                { "tall", { { -5.69, -2.96 }, { -5.3, -1.87 }, { -6.02, -1.55 }, { -6.44, -2.72 }, { -5.69, -2.96 } } },
                { "tall", { { -7.18, -2.43 }, { -6.97, -1.83 }, { -7.71, -1.56 }, { -7.92, -2.18 }, { -7.17, -2.44 } } },
                { "tall", { { -8.4, -2.14 }, { -8.5, -1.72 }, { -8.45, -1.4 }, { -9.09, -1.46 }, { -9.67, -1.89 }, { -10.11, -2.47 }, { -10.39, -3 }, { -10.43, -4.28 }, { -10.13, -4.81 }, { -9.9, -4.99 }, { -9.3, -4.39 }, { -9.49, -3.74 }, { -9.43, -3.5 }, { -9.48, -3.34 }, { -9.53, -3.3 }, { -9.33, -3.08 }, { -9.22, -3.12 }, { -9.08, -2.93 }, { -8.94, -2.55 }, { -8.78, -2.42 }, { -8.39, -2.15 } } },
                { "tall", { { -8.75, -4.66 }, { -9.01, -5.39 }, { -8.24, -5.75 }, { -7.97, -5.96 }, { -7.98, -6.19 }, { -7.7, -6.36 }, { -7.47, -6.12 }, { -7.44, -6 }, { -7.49, -5.98 }, { -7.37, -5.51 }, { -7.44, -5.33 }, { -7.78, -5.29 }, { -7.94, -5.29 }, { -8.09, -5.15 }, { -8.07, -4.97 }, { -8.73, -4.66 } } },
            },
        },
        { -- piece 3
            name = "Noxious Fleshgardens", guid = "edae23", x = 8, z = 8,
            skills = { { "Hazardous", 3 } },
            outline = { { 5.2, 6.74 }, { 5.7, 5.24 }, { 6.2, 4.74 }, { 6.95, 4.49 }, { 8.2, 4.49 }, { 10.45, 5.99 }, { 10.7, 6.24 }, { 10.7, 8.24 }, { 10.45, 9.49 }, { 10.2, 9.99 }, { 9.45, 10.74 }, { 8.7, 11.24 }, { 8.2, 11.49 }, { 7.2, 11.49 }, { 6.45, 11.24 }, { 5.95, 10.74 }, { 5.2, 7.49 } },
            regions = {
                { "tall", { { 9.61, 5.72 }, { 8.89, 5.74 }, { 8.98, 6.15 }, { 9.64, 6.31 }, { 9.81, 6.5 }, { 10.02, 6.41 }, { 9.99, 6.24 }, { 10.12, 6.06 }, { 9.6, 5.71 } } },
                { "tall", { { 10.38, 7.08 }, { 9.83, 6.81 }, { 9.42, 6.78 }, { 9.09, 6.95 }, { 10.03, 7.37 }, { 10.3, 7.44 }, { 10.39, 7.31 }, { 10.37, 7.08 } } },
                { "tall", { { 10.31, 8 }, { 9.82, 7.69 }, { 9.2, 7.68 }, { 9.2, 7.77 }, { 9.76, 8.18 }, { 9.88, 8.53 }, { 10.15, 8.54 }, { 10.27, 8.38 }, { 10.23, 8.14 }, { 10.32, 8.03 }, { 10.26, 7.95 } } },
                { "tall", { { 9.29, 8.64 }, { 9.83, 8.99 }, { 10.05, 9.55 }, { 9.94, 9.61 }, { 9.63, 9.61 }, { 9.29, 8.66 } } },
                { "tall", { { 5.73, 7.34 }, { 6.33, 6.9 }, { 6.3, 6.32 }, { 5.68, 6.53 }, { 5.49, 6.83 }, { 5.7, 7.37 } } },
                { "tall", { { 6.56, 7.39 }, { 6.23, 8.16 }, { 6.04, 8.21 }, { 5.84, 8 }, { 6.15, 7.58 }, { 6.55, 7.39 } } },
                { "tall", { { 6.79, 8.19 }, { 6.44, 8.98 }, { 6.31, 9.04 }, { 6.17, 8.84 }, { 6.04, 8.79 }, { 6.26, 8.38 }, { 6.61, 8.2 }, { 6.81, 8.18 } } },
                { "tall", { { 6.6, 9.27 }, { 6.67, 9.47 }, { 6.57, 9.96 }, { 6.31, 10 }, { 6.17, 9.86 }, { 6.39, 9.44 }, { 6.61, 9.26 } } },
            },
        },
        { -- piece 6
            name = "Noxious Fleshgardens", guid = "3a6d0a", x = 1, z = 13,
            skills = { { "Hazardous", 3 } },
            outline = { { -1.49, 12.8 }, { -0.24, 11.55 }, { 1.51, 11.55 }, { 2.76, 12.3 }, { 3.51, 13.05 }, { 3.51, 13.8 }, { 2.51, 14.3 }, { -0.49, 14.3 }, { -0.99, 14.05 }, { -1.49, 13.55 } },
            regions = {
                { "tall", { { 1.86, 12.57 }, { 2.36, 12.58 }, { 2.56, 12.39 }, { 2.77, 12.48 }, { 2.76, 12.59 }, { 3.02, 12.68 }, { 2.97, 12.76 }, { 3.24, 12.88 }, { 3.26, 13.01 }, { 3.47, 13.13 }, { 3.51, 13.25 }, { 3.34, 13.48 }, { 3.48, 13.6 }, { 3.46, 13.72 }, { 3.27, 13.74 }, { 3.08, 13.66 }, { 2.93, 13.93 }, { 2.76, 13.96 }, { 2.53, 13.83 }, { 2.35, 13.73 }, { 1.82, 13.72 }, { 1.64, 13.41 }, { 1.68, 13.05 }, { 1.86, 12.76 }, { 1.86, 12.55 } } },
            },
        },
    },
}
