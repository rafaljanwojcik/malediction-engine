-- Manual CARD_ID_MAP overrides for the 10 seeker deck boxes.
--
-- Each seeker bag ships its own CustomDeck sprite sheet, so the cards inside
-- use CardIDs that are distinct from the main deckbuilder's CardIDs even
-- when they represent the same card. scripts/build_card_id_map.py matches
-- these by perceptual hash against external reference images; for the
-- seeker + seeker-legacy tiles the best Hamming distance exceeded the safe
-- threshold of 16, so they were left unmapped.
--
-- Rather than loosen the threshold globally (and risk mismatching unrelated
-- cards), this file hand-maps the 13 entries the unpack flow actually needs:
-- one Seeker card and (where missing) one Legacy card per seeker bag.
--
-- Verified via live Setup.unpack_deck_box inspection: every CardID below was
-- observed in the named seeker's bag deck at tile 24 (Seeker) or tile 25
-- (Legacy).

local SEEKER_OVERRIDES = {
    -- Seekers (each bag's tile 24)
    [17024] = "Sigrith Andravos",
    [17224] = "Auric Evenhand",
    [17324] = "In'Gor, the Spiritbound",
    [17424] = "Polinore, Prime Archivist",
    [17524] = "Thundersteps",
    [17624] = "Vorendal, the Dreadheart",
    [17724] = "Countess Morrida Umberland",
    [17924] = "Griza, Lingering Wound",
    [18024] = "Londriel, Spellwarden",
    -- Legacies (each bag's tile 25) not already mapped by build_card_id_map.py
    [17225] = "Will of the Forge",
    [17325] = "Effigy of Chaos",
    [17425] = "Runefold Gauntlet",
    [18025] = "Ark of Lamentation",
}

-- The two Seeker decks of November 2026 (docs/dev/new_seeker_decks_scope.md).
-- Each face was matched to the deck builder's card image (identical pictures,
-- 2026-12-07). The Mad Jonru ids are the ones scripts/fix_pack_card_ids.py
-- gives that bag (92800-92831); the official file's 18000-18031 collide with
-- Londriel's sheet.
local SEEKER_DECKS_2026_11 = {
    -- Nar'Tak Seeker Deck
    [18100] = "Intemerate Charm",
    [18200] = "Anga-Kith Fangs",
    [18300] = "Hunter's Scenthound",
    [18400] = "Striga Hunter",
    [18500] = "Helena, Bane of the Striga",
    [18600] = "Break the Striga",
    [18700] = "Speak no Evil",
    [18800] = "For Hate's Sake",
    [18900] = "Nar'Tak Bluebane",
    [19000] = "Guise of the Videre",
    [19100] = "Anga Pummeler",
    [19200] = "Anga Ravager",
    [19300] = "Ka'Raa, Eyes of Avakra",
    [19400] = "Warana",
    [19500] = "Ritual of the Bloodfruit",
    [19600] = "Triumph Over Weakness",
    [19700] = "Knight of the Takras",
    -- Mad Jonru Seeker Deck
    [92800] = "Lobotomy",
    [92801] = "Lobotomy",
    [92802] = "Jonru's Mastercraft",
    [92803] = "Liastrum Mindcage",
    [92804] = "Liastrum Mindcage",
    [92805] = "Jonru's Collector",
    [92806] = "Jonru's Collector",
    [92807] = "Jonru's Collector",
    [92808] = "Abyssal Hybrid",
    [92809] = "Abyssal Hybrid",
    [92810] = "Chimer Fleshgrafter",
    [92811] = "Chimer Fleshgrafter",
    [92812] = "Experiment 2, Alekia",
    [92813] = "Chimer Improvement",
    [92814] = "Chimer Improvement",
    [92815] = "Chimer Improvement",
    [92816] = "Body Harvest",
    [92817] = "Body Harvest",
    [92818] = "Body Harvest",
    [92819] = "Whispers from the Epitaph",
    [92820] = "Whispers from the Epitaph",
    [92821] = "Expropriate",
    [92822] = "Tormented Head",
    [92823] = "Abyssal Hybrid",
    [92824] = "Mad Jonru, Starving Maw",
    [92825] = "Malwat Cauldron",
    [92826] = "Corpseleech",
    [92827] = "Corpseleech",
    [92828] = "Corpseleech",
    [92829] = "Preserved Atrocity",
    [92830] = "Preserved Atrocity",
    [92831] = "Epitaph Librarian",
}

if CARD_ID_MAP then
    for cid, name in pairs(SEEKER_OVERRIDES) do
        CARD_ID_MAP[cid] = name
    end
    for cid, name in pairs(SEEKER_DECKS_2026_11) do
        CARD_ID_MAP[cid] = name
    end
end
