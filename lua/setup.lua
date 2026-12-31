-- Setup: game setup flow ported from mod_extracts/global_script.lua.
--
-- Handles standard 2-player setup: clone objects, position trackers,
-- deck spawner activation, deployment zone selection, camera management.
--
-- Non-standard modes (Allegiance, Nemesis, Intro) remain stubbed.

Setup = {}

-- ============================================================
-- Object definitions for standard 2-player setup
-- ============================================================

local SETUP_OBJECTS = {
    {
        name = "rulebook",
        guid = "2b3542",
        position = { -28.00, 0.95, 0.00 },
        rotation = { 0.00, 90.00, 180.00 },
    },
    {
        name = "relic_deck",
        guid = "5a4326",
        -- Before the official mod's 11 November 2026 update (the dev save).
        old_guid = "05485f",
        position = { -17.00, 1.05, -7.00 },
        rotation = { 0.00, 90.00, 180.00 },
    },
    {
        name = "initiative_token",
        guid = "bb6351",
        position = { -22.00, 1.00, 0.00 },
        rotation = { 0.00, 90.01, 0.00 },
    },
    {
        name = "red_tracker",
        guid = "ed55e6",
        position = { 11, 1.05, -16.5 },
        rotation = { 0, 180, 0 },
    },
    {
        name = "blue_tracker",
        guid = "bc4615",
        position = { -11, 1.05, 16.5 },
        rotation = { 0, 0, 0 },
    },
    {
        name = "husk_1",
        guid = "f47c55",
        position = { -20, 1.05, -2.5 },
        rotation = { 0, 0, 0 },
    },
    {
        name = "husk_2",
        guid = "191117",
        position = { -20, 1.05, 0 },
        rotation = { 0, 0, 0 },
    },
    {
        name = "husk_3",
        guid = "80dd5a",
        position = { -20, 1.05, 2.5 },
        rotation = { 0, 0, 0 },
    },
    {
        name = "husk_4",
        guid = "689cd5",
        position = { -20, 1.05, 5 },
        rotation = { 0, 0, 0 },
    },
}

-- Deck spawner positions for standard 2-player
local SPAWNER_POSITIONS = {
    Red = { position = { 0, 1.69, -28 }, camera = { 0, 3, -26 }, yaw = 0 },
    Blue = { position = { 0, 1.69, 28 }, camera = { 0, 3, 26 }, yaw = 180 },
}

-- Faction full-component boxes (cloned to table side for veteran setup)
local FACTION_BOXES = {
    { name = "legion_full_box", guid = "6543df", position = { 55.00, 3.39, -7.50 }, rotation = { 0, 90, 0 } },
    { name = "spheres_full_box", guid = "f1e2c7", position = { 55.00, 3.39, -2.50 }, rotation = { 0, 90, 0 } },
    { name = "primal_full_box", guid = "9c8cf0", position = { 55.00, 3.39, 2.50 }, rotation = { 0, 90, 0 } },
    { name = "throne_full_box", guid = "e1281a", position = { 55.00, 3.39, 7.50 }, rotation = { 0, 90, 0 } },
}

-- v14.2.2 Reinforcement Pack bags (28 new cards, 12 unit types), cloned to
-- the table side next to the seeker deck boxes. Author's coordinates from
-- setupVeteran's objectsToSetup table.
local REINFORCEMENT_PACKS = {
    { name = "order_rp1", guid = "667210", position = { -57.50, 1.70, 13.50 }, rotation = { 0, 90, 0 } },
    { name = "legion_rp1", guid = "57b675", position = { -57.50, 1.70, 18.00 }, rotation = { 0, 90, 0 } },
    { name = "primal_rp1", guid = "1e6aa2", position = { -51.50, 1.70, 13.50 }, rotation = { 0, 90, 0 } },
    { name = "conclave_rp1", guid = "ce7da5", position = { -51.50, 1.70, 18.00 }, rotation = { 0, 90, 0 } },
}

-- Extra objects for veteran setup (dice, FAQ book)
local VETERAN_EXTRAS = {
    { name = "d20_blue", guid = "ad829c", position = { -5.00, 1.05, 16.5 }, rotation = { 0, 90, 0 } },
    { name = "d20_red", guid = "c3961f", position = { 5.00, 1.05, -16.5 }, rotation = { 0, 90, 0 } },
    { name = "faqBook", guid = "c73d38", position = { -35, 1.15, 0 }, rotation = { 0, 90, 0 } },
}

-- Seeker data for selection UI
local SEEKER_LIST = {
    { key = "sigrith", name = "Sigrith Andravos", faction = "throne", guid = "a68ad4" },
    { key = "auric", name = "Auric Evenhand", faction = "throne", guid = "5d3247" },
    { key = "thundersteps", name = "Thundersteps", faction = "primal", guid = "16741c" },
    { key = "ingor", name = "In'Gor, the Spiritbound", faction = "primal", guid = "7fc030" },
    { key = "nartak", name = "Nar'Tak Bluebane", faction = "primal", guid = "c6c7e7" },
    { key = "vorendal", name = "Vorendal, the Dreadheart", faction = "fallen", guid = "fe4475" },
    { key = "morrida", name = "Countess Morrida", faction = "fallen", guid = "46ea36" },
    { key = "polinore", name = "Polinore, Prime Archivist", faction = "spheres", guid = "57ae15" },
    { key = "londriel", name = "Londriel, Spellwarden", faction = "spheres", guid = "7b0cef" },
    { key = "jonru", name = "Mad Jonru, Starving Maw", faction = "spheres", guid = "ec27f7" },
    { key = "griza", name = "Griza, Lingering Wound", faction = "neutral", guid = "0fe141" },
    { key = "liena", name = "Liena, Who Dreams", faction = "neutral", guid = "4f1d07" },
}

local FACTION_DISPLAY = {
    throne = { name = "Order of the Shattered Throne", color = "#FFD700" },
    primal = { name = "Primal Blood", color = "#FF4444" },
    fallen = { name = "Legion of the Fallen", color = "#88CC88" },
    spheres = { name = "Conclave of the Spheres", color = "#4488FF" },
    neutral = { name = "Neutral", color = "#CCCCCC" },
}

-- The art of the seeker menu (S231, owner's requests of 2026-12-10): each Seeker is a portrait tile with its
-- official faction badge in the corner (the diamond printed in the top-right corner of its Seeker card, single
-- or mixed). Portraits are cut from the Seeker card art (Auric and Polinore from the deck box front, where
-- the name banner does not cover the forehead). Hosted on the owner's Steam Cloud; addresses after STEAM_UGC.
local STEAM_UGC = "https://steamusercontent-a.akamaihd.net/ugc/"
local PORTRAIT_ART = {
    sigrith = "15787530899577410035/F7AB567F5FE4B5C2EB976747D866887A191E45D1/",
    auric = "14084707969204197928/7140F6B8ECF7C292A6D475F2474692F97A3BB626/",
    thundersteps = "17418171592206414474/AC7DCC04A1511275BC0B675ED70259D17A8BDCDF/",
    ingor = "13009912180079701346/AD51F56BA4BBEB2E194DC5B81E4BECCE22D1B4A1/",
    nartak = "11410608794407756610/5A3DE9D9DAB5A58189D3ACCC80D4E6168A5AC65D/",
    vorendal = "14844857932140267754/C23F835D80896C3DE2648D5B079BFB15BFC63541/",
    morrida = "11187225973673619730/4D753DC61361C7194A14FEC00009B26B73C4817E/",
    polinore = "15598117471941833219/1995418DF6E093FF5BE7F4029FF7A78E5E3B1003/",
    londriel = "11834313029015008008/CECE6AE78F1531F7AFE267D822FA61403D900CD8/",
    jonru = "11223967707279896634/086FBF12F2ADC608B430E4E8CF2FBA583011954D/",
    griza = "16070546523732854551/D9FFF1CDFEF0A80617419AEA8E9F8DCD42BCFFA1/",
    liena = "14806027519959458076/0C11E3C909A6579B4FA007990ED72E71E1701EA8/",
}
-- S387 (owner, 2026-12-28): the Decks loading card's matchup pictures, one pre-blurred wide picture per Seeker per
-- side (key -> { red = address, blue = address }, after STEAM_UGC), registered as engineSeekerVs_<key>_red / _blue.
-- Each is 900 x 830: full height of the loading card, opaque on its outer side and fading to fully transparent at
-- its inner edge, which lies 150 px past the card's middle (lua/decks_ui.lua D.VS_ART_W). Empty until they are
-- made; a Seeker without one keeps its portrait on that card.
local VS_ART = {
    sigrith = {
        red = "11350741401611032495/0A0BDC5CBA1AC00657B1E5BD70897764728BE1E5/",
        blue = "10066925424402628741/3D0488FEF8CEA8A79C1E9D0D78B6509558ADD0B5/",
    },
    auric = {
        red = "12935428829537783748/59525D517804A60BACFDD7CD115C5109AFAEFE8B/",
        blue = "14363691990183863455/E618F2619C0CDF6114A165AFFFC70FEE08D77FC6/",
    },
    thundersteps = {
        red = "15084564423665275636/FB7C99507DD612B66ED9E3E3EBC66419E3EC7286/",
        blue = "11745373804619017666/36EC00F715180875599028151927445BD72211B7/",
    },
    ingor = {
        red = "15662198281995400085/9710C88C8DE50182316EADF067CDFA21096EC091/",
        blue = "17970977731904204473/C12FB63F2260736719D6BAD297F287A716CB3107/",
    },
    nartak = {
        red = "11482443138524715696/D1F9CDDA9BF2BBBEF629992BB2F919703B69741D/",
        blue = "11155764633795920393/59205E6D2F0D3FD54B9246848619DF26212956F2/",
    },
    vorendal = {
        red = "14103969706341765360/01BF8253869BEBB0B77A6D6A38747FC63B60198E/",
        blue = "10783239727525168008/D25A65F519EDCF7BC68091114A03A8D6716A4EBD/",
    },
    morrida = {
        red = "9869788957398168995/5DB85B2B9E81CAFF339FE8A00060D33E6B9F1703/",
        blue = "18165556259617624038/0565281E66EFCEC9B86F76DA57DFD1A9DF51C2FF/",
    },
    polinore = {
        red = "16962539566465738926/52E265B000F8FEFED9A117E658E7E95B5C8217E5/",
        blue = "18250080974683893208/2F91973F77820EAB49AD95DA7069EC73E629AE5F/",
    },
    londriel = {
        red = "13090049534483792946/14A5393B557046E54392522FE72D947C210794ED/",
        blue = "11010876623464042384/D2FBDE24D1B4555910E9AA24FBC2C7E731E143C5/",
    },
    jonru = {
        red = "11231789485340196782/E4C888412AA9BA964242348C2E9CF9A71DE47B1A/",
        blue = "17932395721961955718/65955B79335A4A5EDA4A2D8CCEBCEF1D67B7633C/",
    },
    griza = {
        red = "14533465528165379442/573C5720261B3E3913FEA9206FAB48F599084951/",
        blue = "11932675118092495227/DF4155C126977E2AAC6717EEF720C9AB5F7AEEA9/",
    },
    liena = {
        red = "11056840451561596380/A3E395B17E92E759A119420BD6FD8F97843304B3/",
        blue = "9342669538402617142/14949C3B41BE7B0AB76837F8ABEDED7BE37668B9/",
    },
}
Setup.VS_ART = VS_ART
local BADGE_ART = {
    sigrith = "13664591703012575574/89D47877A873B97B818B38D1B75F4B190E6BF7F5/",
    auric = "17539752375840981421/E32000E0692BB22F06BF0E0E2C0ABD703A68FAC5/",
    thundersteps = "9663979020629977339/C668B6FCCC5A647E09AD6EC47BE97087F7A333B1/",
    ingor = "16510915468776876637/03B6AB9D354BEB7065E53E2BE05B8238F7951D9C/",
    nartak = "11265248004485300851/EF3E5A037F7B455B86884640A9158794170892E3/",
    vorendal = "12953696427968323508/C9ECC00F77FAF19C67EE73B98E94118A2295B127/",
    morrida = "12398683699476081997/8B2F59E5C4E8336EEC1A48DFEB4DAD4E9A4B904B/",
    polinore = "12913482274941882476/128A14AD691801049FEB8348E86F50DDC7DA6954/",
    londriel = "17093894922613194745/1EF26996ED047C1626A980F2DF4080822C2E78E7/",
    jonru = "16347665255822591298/031B6DD05FC8D36FC0EA66510A8055EBBFB25B8F/",
    griza = "17670400551614101527/90545ECA407E8AC18B8BCF5D77335E785F6C9251/",
    liena = "17073747285916790109/6D4F323F0E98274301373356890B25CDDBF3D9FA/",
}
-- Liena's badge is the one on her Seeker card, Kar-Mamok ("Liena, Who Dreams" is her Legacy and has none).
-- the tile of the "use the Deck Importer" choice (key "none"); drawn for the engine
local CUSTOM_DECK_ART = "16664897575394896528/7D73B1B8CEE476A4EA4507EDD4D04AE2E7C0B330/"
-- The landing menu's art (lua/ui.lua, engineLanding): three banners cut from Seeker card art (Sigrith; Nar'Tak
-- against Mad Jonru; Griza) and three level icons drawn for the engine. On the owner's Steam Cloud, 2026-12-11.
-- Sigrith and Griza are cut from the deck box fronts (the card's name banner covers the top of their heads).
local MENU_ART = {
    bot = "11176663606075857762/C3A4F1B100CC8B1F5A5B202D36D6358638042F01/",
    easy = "17813750812752528335/8EB868EDC403D99A904CEBCC0E824A723BDF1714/",
    friend = "15073477045846035506/838E1E65CF00E0B9176A64D4318216F02C996963/",
    hard = "11334418619528447870/600B55CAAFF26FC01EE8B534E1BA484E881794AC/",
    learn = "10324448137450370698/FAA026CDF818B41EDA0EF1039E20CCF67133E8D1/",
    normal = "16058132031125896139/CE2BE26901650BC67C614A76AC6CA1D2C18DEA94/",
    -- the Deck Workshop card: a card in a flask, drawn for the engine (2026-12-28)
    workshop = "10174508317127926980/4C2ABAE4987951342F66CD8FAD80B0E5BDC25D7A/",
    -- the Malediction Stats logo (used with their permission) and the card magnifier of the deck screens
    mstats = "9602339457764116068/4B92ADA6F9C059B30E32357209BF1D6E58E273BD/",
    -- the Top ranked deck icon: a card with rising bars, drawn for the engine (2026-12-29); since S407 only the Deck
    -- Workshop's counter column shows it
    ranked = "17446178854760287872/44315A6CA122FCD60629BBAD3FC9CB9B8DB44174/",
    -- S407: the Male Lab channel's icon (the owner's channel; the Decks screen's Male Lab pick and the Hard opponent's
    -- Strategist (Male Lab) style), on the owner's Steam Cloud
    malelab = "15148977964871933637/DD23578BFBEEBC9C4E45E6A6F09742ACEBF233CB/",
    -- S418 (owner, 2026-12-30): a Male Lab pick's list icon by where the pick started (lua/decks_ui.lua
    -- D.MALELAB_ICON_BY_FROM): the Male Lab icon with the Malediction Stats mark, or the malediction.gg mark, in a
    -- circle at its lower right; on the owner's Steam Cloud
    malelab_mgg = "13134433794045244594/A517D700AC9D772EAF30ECACC77CC281CBFCD6EB/",
    malelab_mstats = "10384523141653192772/BC49D1C3E12A8755660076AE870120DADAB1CD04/",
    -- S407 round 5 (owner, 2026-12-29): the Decks screen's credit badges (lua/decks_ui.lua D.BADGES: "Deck",
    -- "Advice", "Tuned", "Play style"), drawn for the engine; the official box, Malediction Stats, Seekers of the
    -- Malediction, malediction.gg, Male Lab, Base, Strategist and a custom deck
    badge_base = "11657426674515832901/22A239E94D0F877EBA0B214A5A96042E383522EF/",
    badge_box = "13344583411911577144/C33A98B70039A99DEC1E66B172CAA658BE4CE7A9/",
    badge_custom = "13705451696429064958/3F7ED9905E90DB45346306E085D3D30B04549950/",
    badge_malelab = "16444101275646389006/DC308541AF6FFB9E04D8A089F4B7BF14EE5678D2/",
    badge_mgg = "15467839103822536745/FBAC310C11C5889AD8817874C9A3E4661BCF6E08/",
    badge_mstats = "10259937428557457598/7CAB457129C1D018C29969DFC8D1C8099C4178AA/",
    badge_sotm = "17882503050403484682/A89204AF031D81FF35741C671EC5AC038C0F7884/",
    badge_strategist = "16971952715952524012/A70E457832F37B0B1E326B5728E0F2CF809CFE4A/",
    zoom = "14359529208525420735/6D42366F3BE63ACB3E28494C8A694BF9C6B22204/",
}
-- The seeker panel's background (owner's choice, 2026-12-16): the mod's card back twisted into a round vortex
-- at each side, red on the left and blue on the right; past each vortex its arms die out into one even colour
-- that shades from red to blue across the middle (lines across the middle were tried and refused).
-- A picked card sits on its vortex's centre. Made for the engine; on the owner's Steam Cloud, 2026-12-16.
local PANEL_ART = "16262354555807058630/A00F03924C56AF2E14CBC3E1D1C0A0E0AE974A91/"
-- S417 (owner, 2026-12-30): the Deck Workshop's shine (lua/analyser_ui.lua A.SHINE_IMAGE), a white picture whose
-- alpha is a soft horizontal bump, registered as the custom UI asset "engineShine". Its address: a full address,
-- or the part after the Steam Cloud's ugc/ as the pictures above. The session owner fills it in once the picture is
-- uploaded; while it is empty the asset is not registered and nothing shines (the waiting parts stay still and grey).
Setup.SHINE_URL = "17484242749731778647/76A2C87669675E17C84FB851567BB28F4C377432/"
local MENU_ART_KEYS = {
    "badge_base",
    "badge_box",
    "badge_custom",
    "badge_malelab",
    "badge_mgg",
    "badge_mstats",
    "badge_sotm",
    "badge_strategist",
    "bot",
    "easy",
    "friend",
    "hard",
    "learn",
    "malelab",
    "malelab_mgg",
    "malelab_mstats",
    "mstats",
    "normal",
    "ranked",
    "workshop",
    "zoom",
}
local TILE_SIZE = 76
local TILE_GAP = 6
local TILE_FRAME = 3
local TILE_BADGE = 26
-- a tile's frame and its portrait's tints (normal|hover|pressed|disabled): unpicked, picked for Red, for Blue
local FRAME_IDLE = "#2a2a40"
local FRAME_SIDE = { red = "#FF4444", blue = "#4488FF" }
local TINT_IDLE = "#B4B4B4|#FFFFFF|#8C8C8C|#B4B4B488"
local TINT_PICKED = "#FFFFFF|#FFFFFF|#C8C8C8|#FFFFFF88"
-- the pop-out over the portrait under the pointer: the portrait at POP_ART, a frame, a name plate under it
local POP_ART = 150
local POP_FRAME = 3
local POP_PLATE = 40
local PANEL_PAD = 16
local NAME_HINT = "Pick a Seeker"
local NAME_HINT_COLOR = "#888888"
local CUSTOM_DECK_NAME = "Custom deck (Deck Importer)"
local ART_KEYS = {}
for key in pairs(PORTRAIT_ART) do
    ART_KEYS[#ART_KEYS + 1] = key
end
table.sort(ART_KEYS)

-- Build a lookup from key to SEEKER_LIST entry
local SEEKER_BY_KEY = {}
for _, s in ipairs(SEEKER_LIST) do
    SEEKER_BY_KEY[s.key] = s
end

-- Asset positions for unpacking deck boxes (from original global_script.lua).
--
-- THE INVARIANT, pinned by spec/s28_papercuts_spec.lua: Red owns the +x half
-- and Blue the -x half, so every slot mirrors -- Blue.x == -Red.x and
-- Blue.z == -Red.z, at the same height. The ROTATIONS deliberately do not
-- mirror: pitch and roll are shared (they are how the object lies, not which
-- way it faces), while the y-facing is per slot -- the three card slots face
-- their seated player 180 apart, terrain and the terrain bag are flat and read
-- 0 on both sides, and the die is a settled physical pose (176.83, not 180).
--
-- S28 #14: Blue.terrain used to read x = +17, on RED's half. Harmless, and
-- verified harmless rather than assumed: this table is file-local and is read
-- in exactly three places -- `assets.terrain_bag` and `assets.deck` below, and
-- `assets[item.slot]` in unpack_deck_box, where `item.slot` is whatever
-- classify_seeker_deck_card returned and its only exits are "legacy", "seeker"
-- and nil. `terrain` and `die` therefore have NO reader anywhere in the engine
-- and never positioned anything. Corrected for the next reader who gives one of
-- them a reader.
local ASSET_POSITIONS = {
    Red = {
        deck = { position = { 17, 1.05, -13.00 }, rotation = { 0, 180, 180 } },
        -- legacy and seeker sit "above" the deck (toward the battlefield):
        -- legacy directly above the deck, seeker one column further out.
        -- Their old slots (20, -13) and (23, -13) are now discard/banish.
        legacy = { position = { 17, 0.96, -9.00 }, rotation = { 0, 180, 0 } },
        seeker = { position = { 20, 0.96, -9.00 }, rotation = { 0, 180, 0 } },
        terrain = { position = { 17, 0.96, -2.00 }, rotation = { 0, 0, 0 } },
        die = { position = { 6, 1.37, -16.50 }, rotation = { 10.81, 0, 198 } },
        terrain_bag = { position = { 11, 0.77, -19.50 }, rotation = { 0, 0, 0 } },
    },
    Blue = {
        deck = { position = { -17, 1.05, 13.00 }, rotation = { 0, 0, 180 } },
        legacy = { position = { -17, 0.96, 9.00 }, rotation = { 0, 0, 0 } },
        seeker = { position = { -20, 0.96, 9.00 }, rotation = { 0, 0, 0 } },
        terrain = { position = { -17, 0.96, 2.00 }, rotation = { 0, 0, 0 } },
        die = { position = { -6, 1.37, 16.50 }, rotation = { 10.81, 176.83, 198 } },
        terrain_bag = { position = { -11, 0.77, 19.50 }, rotation = { 0, 0, 0 } },
    },
}

---The per-seat asset slot table, for tests and for anything that needs to know
---where a seat's assets are parked without duplicating the numbers.
---
---An accessor rather than promoting ASSET_POSITIONS to a module field: it stays
---file-local, so the three readers below cannot be joined by a fourth without
---going through here. Returns the LIVE table (read-only by convention -- a copy
---would let a spec pass no matter what setup.lua actually holds, which is
---exactly the failure the mirror invariant exists to prevent).
---@return table positions Keyed by "Red" / "Blue", then by slot name
function Setup._asset_positions()
    return ASSET_POSITIONS
end

-- Model grid placement config
local MODEL_CONFIG = {
    Red = { start = { 16.5, 1.1, -17 }, dx = 2.5, dz = -2.5, columns = 6 },
    Blue = { start = { -16.5, 1.1, 17 }, dx = -2.5, dz = 2.5, columns = 6 },
}

-- Button color presets for seeker selection

-- How long the relic-display settle hop waits between attempts, and how many
-- attempts it gets, before it gives up and says so. See the hop in
-- `Setup.start_standard`: 10 x 30 frames is ~5 seconds at 60 fps, which is an
-- order of magnitude more than four `takeObject` animations need, and it is
-- bounded so a display that genuinely cannot be scanned (the relic deck clone
-- destroyed, the cards dragged away) stops scheduling frame hops for the rest of
-- the session instead of retrying forever.
local RELIC_SETTLE_FRAMES = 30
local RELIC_SETTLE_ATTEMPTS = 10
-- After the settle hop gives up, one more scan this many frames later (about ten
-- seconds at 60 fps), and another when the first end phase opens. See
-- `Setup.retry_relic_display_scan`.
local RELIC_LATE_RETRY_FRAMES = 600

-- Deployment zone button positions on battlefield (relative)
local ZONE_BUTTON_POSITIONS = {
    { -0.85, 0.1, 0.85 },
    { 0.85, 0.1, 0.85 },
    { -0.85, 0.1, -0.85 },
    { 0.85, 0.1, -0.85 },
}

-- ============================================================
-- Internal state
-- ============================================================

local cloned_objects = {}
local relic_deck_obj = nil
local seeker_selection = { red = nil, blue = nil }

-- ============================================================
-- New-game reset
-- ============================================================

--- The Events handler set as it stands after every module has registered, taken
--- once by `Setup.capture_pristine_events()` from `onLoad`. `nil` until then.
---
--- Not serialized and not meant to be: it holds live closures.
---@type table|nil
Setup._pristine_events = nil

---Record the handler set that exists purely because the modules were LOADED.
---
---🔴 CALL THIS FROM `onLoad` ONLY, AND EARLY. Every registration made after this
---point is treated as belonging to the game in progress and is DISCARDED by
---`Setup.reset_for_new_game`. That is correct for the per-unit / per-cast / per-
---terrain handlers the engine registers during play -- and wrong for anything
---the engine expects to keep. `main.lua`'s own `on_game_over` subscription is
---therefore hoisted ABOVE this call rather than left where it used to sit, at
---the tail of onLoad; if a second onLoad-time subscription is ever added it must
---go in the same place.
---
---Why here rather than at module load: `onLoad` runs after the whole
---concatenated chunk has executed, so it is the earliest point at which all
---module-load subscriptions are guaranteed present -- among them endgame ×1,
---phases ×4, ui ×4, bridge ×5 (`Bridge.register_event_handlers`; the third is
---S51's `bridge_initiative_token`, the fourth and fifth S193's husk-tray cue on
---`on_placement_stage_change` / `on_placement_complete`), placement ×2
---(`Placement._register_event_handlers`) and spells ×4 (`_register_cleanup`,
---`_register_quicken_tracking` ×2, and S193's `_register_cast_line`). COUNTED, by
---loading every file in `lua/_build_order.txt` and walking `Events._handlers` --
---not assumed: 28 in all at S193 (the list above was the original seventeen). The
---last three groups are easy to miss because they register from inside a
---function called at file scope rather than from a bare `Events.on(` line.
---
---🔴 Deliberately BEFORE `EffectRegistry.rehydrate_after_load()`. That call
---re-registers a handler per unit restored from the save, and a snapshot taken
---after it would enshrine the LOADED GAME's per-unit handlers as "pristine" --
---a reset would then restore handlers for units the reset had just deleted.
---(The one engine-wide handler rehydrate also installs, generic Knockback, is
---put back by `EffectRegistry.reset()` inside the reset itself.)
function Setup.capture_pristine_events()
    if Events and Events.snapshot then
        Setup._pristine_events = Events.snapshot()
    end
end

-- ============================================================
-- Physical teardown of the previous game (S46, audit CA-7 as a class)
-- ============================================================
--
-- THE BUG CLASS. `Setup.reset_for_new_game` was a LOGICAL reset: a second game
-- in one VM (`confirmPlayAgain` -> start chain) inherited every object game 1
-- left on the table, and three scanners then read those objects as game 2's --
-- the relic-display scan bound game 1's display cards (CA-7), the husk tray
-- captured eight husks, and `Setup.populate_decks_from_table` absorbed game 1's
-- piles into game 2's decks. Each sweep below is a NAMED LOCAL so a spec (and a
-- mutation) can pin each one separately: spec/s46_teardown_spec.lua.
--
-- 🔴 WHAT IS MEASURED (live TTS, 2026-09-26), and the rule it gives:
--   * m1: on a handle whose object was DESTROYED, `isDestroyed()` and
--     `getGUID()` are safe inside pcall, but `getPosition()` (any method call)
--     from a LATER frame throws a CLR NullReferenceException that BYPASSES
--     pcall and aborts the whole Lua call. `getObjectFromGUID(old)` is nil.
--   * m2: `source.clone()`'s handle reports the NEW guid in the same frame.
--   * m3: straight after `destroyObject(x)`, in the SAME call, x is already
--     ABSENT from `getAllObjects()`, `getObjectFromGUID(guid)` is nil and
--     `isDestroyed()` is true -- while `getPosition()` still answers. The NRE
--     is a later-frame hazard only.
--   * m4: `putObject` into the LOCKED Miniature Pool works. In the SAME frame
--     the bagged object is still listed by `getAllObjects()`, still resolves
--     and still answers `getPosition()` (it is mid-flight); `isDestroyed()` is
--     true at once. NEXT frame it is unlisted and unresolvable, and
--     `getPosition()` is the NRE.
-- So no NRE is reachable inside one teardown call today. The code stays
-- defensive anyway: off a TRACKED handle it reads only `isDestroyed()` and
-- `getGUID()`, re-resolves with `getObjectFromGUID`, and reads position / calls
-- `destroyObject` only on the freshly resolved object; and on every list it
-- walks it reads the GUID FIRST and skips what this pass already destroyed or
-- bagged before touching position or type.

-- Anything at or beyond this |x| is off-table scenery the mod ships (clone
-- templates at x = +-150, seeker boxes, the Miniature Pool at x = 170) and is
-- never ours.
local TEARDOWN_OFF_TABLE_X = 100

---The GUIDs a teardown may never destroy, whatever tracked list names them.
---
---Every clone SOURCE the start chain copies from (SETUP_OBJECTS, FACTION_BOXES,
---VETERAN_EXTRAS, REINFORCEMENT_PACKS, the seeker boxes in SEEKER_LIST) plus every
---static GUID in `Config.GUIDS` EXCEPT the four `*_active` fields, which name
---CLONES (three of them default to stale save GUIDs; `initiative_token_active`
---has no default and exists only once `start_standard` writes it). That covers the relic template
---(5a4326, or 05485f in an older save), the Miniature Pool (9cd3b2), the battlefield, the zones, the deck
---spawners, the templates and the original dice. Belt-and-braces against a clone
---handle reporting its SOURCE guid: m2 says it reports the NEW guid, so the
---source half is expected never to fire.
---@return table<string, boolean>
local function _teardown_refusal_set()
    local refuse = {}
    for _, tbl in ipairs({ SETUP_OBJECTS, FACTION_BOXES, VETERAN_EXTRAS, REINFORCEMENT_PACKS, SEEKER_LIST }) do
        for _, entry in ipairs(tbl) do
            if type(entry.guid) == "string" then
                refuse[entry.guid] = true
            end
        end
    end
    local guids = Config and Config.GUIDS or {}
    for key, value in pairs(guids) do
        if not tostring(key):find("_active$") then
            if type(value) == "string" then
                refuse[value] = true
            elseif type(value) == "table" then
                for _, g in pairs(value) do
                    if type(g) == "string" then
                        refuse[g] = true
                    end
                end
            end
        end
    end
    return refuse
end

---Read an object's x, tolerating both position shapes. nil when unreadable.
---ONLY for a freshly resolved or getAllObjects object -- never a tracked handle.
local function _teardown_x_of(obj)
    local ok, pos = pcall(function()
        return obj.getPosition()
    end)
    if not ok or type(pos) ~= "table" then
        return nil
    end
    local x = pos.x or pos[1]
    return type(x) == "number" and x or nil
end

---The GUID of an object, or nil. Safe on a dead handle (m1).
local function _teardown_guid_of(obj)
    local ok, g = pcall(function()
        return obj.getGUID()
    end)
    if ok and type(g) == "string" and g ~= "" then
        return g
    end
    return nil
end

---True when this pass already destroyed or bagged `guid` -- the skip every list
---walk applies BEFORE reading anything but the GUID.
local function _teardown_done(ctx, guid)
    return ctx.destroyed[guid] == true or ctx.bagged[guid] == true
end

---THE one destroy door every sweep goes through. Refuses the refusal set,
---anything already destroyed OR BAGGED this pass (m4: a bagged object still
---resolves for the rest of the frame, so without the bagged term a GUID door
---reached later would destroy a model the pool is swallowing), anything the
---pool sweep LEFT on the table (`ctx.left`: a pool model with no pool to go
---back to belongs to the pool, not to us -- S47), anything that no longer
---resolves, and anything off-table; otherwise destroys the FRESHLY RESOLVED
---object and books it under `count_key`.
---@param ctx table teardown context (refuse, destroyed, bagged, left, counts)
---@param guid string|nil
---@param count_key string
---@return boolean destroyed
local function _teardown_destroy_guid(ctx, guid, count_key)
    if type(guid) ~= "string" or guid == "" then
        return false
    end
    if ctx.refuse[guid] or ctx.destroyed[guid] or ctx.bagged[guid] or ctx.left[guid] then
        return false
    end
    local ok_obj, obj = pcall(getObjectFromGUID, guid)
    if not ok_obj or not obj then
        return false
    end
    local x = _teardown_x_of(obj)
    if not x or math.abs(x) >= TEARDOWN_OFF_TABLE_X then
        return false
    end
    local ok = pcall(function()
        destroyObject(obj)
    end)
    if not ok then
        return false
    end
    ctx.destroyed[guid] = true
    ctx.counts[count_key] = (ctx.counts[count_key] or 0) + 1
    return true
end

---Sweep 1: the relic family, by CardID. The deck clone, the four display cards,
---refilled cards, docked relics -- and a `group()`-rebuilt deck whose handle is
---dead -- are all found by what they ARE (`Bridge.is_relic_object`), not by a
---tracked handle. Then `Config.GUIDS.relic_deck_active` is forgotten: it named
---game 1's clone. (Its config.lua default, "d45407", is a STALE SAVE GUID -- the
---relic deck of an old TS_Save_1 game -- and nothing should read it before
---`start_standard` writes the new clone's GUID.)
local function _sweep_relic_family(ctx)
    if Bridge and Bridge.is_relic_object then
        for _, obj in ipairs(getAllObjects() or {}) do
            local guid = _teardown_guid_of(obj)
            if guid and not ctx.refuse[guid] and not _teardown_done(ctx, guid) and Bridge.is_relic_object(obj) then
                _teardown_destroy_guid(ctx, guid, "relics")
            end
        end
    end
    Config.GUIDS.relic_deck_active = nil
end

---Sweep 2: every object the start chain CLONED or unpacked and tracked in
---`cloned_objects` -- husks (the eight-husk tray), trackers, the initiative
---token, rulebook, faction boxes, extras, the seeker-box clone, the unpacked
---decks, standees, seeker and legacy cards. Dead handles are skipped on
---`isDestroyed()` alone (m1). Then the list and `relic_deck_obj` are dropped:
---the list is REPLACED, not cleared in place, so the 3-second tracker-lock
---`Wait.time` a previous start parked walks the new (empty or game-2) list,
---never a dead one.
---
---⚠️ AFTER A VM RELOAD the list is empty (it is a module local, not saved), so
---on a game restored from a save these stay UNTRACKED and this sweep reaches
---none of them: the dice, the rulebook, the four faction boxes, the
---reinforcement packs and the FAQ book. Other doors cover the rest -- husks
---(sweep 6), trackers AND the initiative token (`_sweep_active_trackers`; the
---token by name through `Bridge.find_initiative_token` when its key is gone,
---S51 CA-36), relics (sweep 1), standees (sweep 3), cards and piles (sweeps 4-5).
local function _sweep_tracked_clones(ctx)
    for _, handle in ipairs(cloned_objects) do
        local ok_dead, dead = pcall(function()
            return handle.isDestroyed()
        end)
        if ok_dead and dead == false then
            _teardown_destroy_guid(ctx, _teardown_guid_of(handle), "clones")
        end
    end
    cloned_objects = {}
    relic_deck_obj = nil
    -- S96 F2: a d20 `Bridge.get_player_die` healed onto the table is a clone of
    -- this game too, tracked in Bridge's own ledger (not `cloned_objects`), so
    -- the next start chain's fresh die never lands stacked on it.
    if Bridge and type(Bridge._healed_dice) == "table" then
        for guid in pairs(Bridge._healed_dice) do
            _teardown_destroy_guid(ctx, guid, "clones")
        end
        Bridge._healed_dice = {}
    end
end

---The two Mastery Trackers named by `Config.GUIDS.*_tracker_active`, and (S51
---CA-36) the Initiative token clone named by `initiative_token_active`. The
---`_active$` rule keeps them OUT of the refusal set (they are clones) but, after
---a VM reload, nothing else tracks them (see sweep 2). Destroyed under `clones`
---and the fields nil'd; `start_standard` writes the new clones' GUIDs.
---
---The token is the one of the three a reload genuinely loses: `Config.GUIDS` is
---not saved, `initiative_token_active` has no config.lua default, so on a
---restored game the key is nil. It is then reached BY NAME through
---`Bridge.find_initiative_token` ("Initiative", |x| < 100 -- never the storage
---source at x = -155, which the refusal set also covers as bb6351).
---
---⚠️ The config.lua defaults, 83b26e / e948b2, are REAL trackers in the dev save
---TS_Save_1 (at x = +-11), so on that save the FIRST teardown destroys them.
---Intended: `start_standard` clones a fresh pair straight after.
local function _sweep_active_trackers(ctx)
    for _, key in ipairs({ "red_tracker_active", "blue_tracker_active", "initiative_token_active" }) do
        local guid = Config.GUIDS[key]
        if guid == nil and key == "initiative_token_active" and Bridge and Bridge.find_initiative_token then
            local ok, tok = pcall(Bridge.find_initiative_token)
            if ok and tok then
                guid = _teardown_guid_of(tok)
            end
        end
        _teardown_destroy_guid(ctx, guid, "clones")
        Config.GUIDS[key] = nil
    end
    if Bridge then
        Bridge._initiative_token_guid = nil
    end
end

---One standee reached by sweep 3. Bagged back into the Miniature Pool ONLY if
---`Bridge.take_standee_from_pool` took it from there (`Bridge._pool_taken`);
---any other stray standee -- a restored save's unpacked model, a Deck-Importer
---model taken from the importer's own pool CLONE -- is destroyed under
---`standees_destroyed`, so the real pool does not grow by a model per game.
---
---Refuses anything that is not a standee (`Bridge.is_standee_object`): a unit
---deployed with no model binds `guid = card_guid` (`Bridge.place_unit`), and
---putting that CARD into the pool would lose it from sweep 4 (F1).
---
---m4: `putObject` into the LOCKED pool lands (qty 155 -> 156) -- no unlock
---needed. The object stays listed and resolvable for the rest of the frame,
---which is why `ctx.bagged` is honoured by every later door.
local function _teardown_standee(ctx, pool, guid)
    if type(guid) ~= "string" or guid == "" then
        return
    end
    -- `ctx.left`: a pool model this pass already LEFT on the table (no pool, or
    -- its putObject failed). Sweep 3's three doors can each reach the same model;
    -- without this it would be retried and counted once per door (R1).
    if ctx.refuse[guid] or _teardown_done(ctx, guid) or ctx.left[guid] then
        return
    end
    local ok_obj, obj = pcall(getObjectFromGUID, guid)
    if not ok_obj or not obj then
        return
    end
    if not (Bridge and Bridge.is_standee_object and Bridge.is_standee_object(obj)) then
        return
    end
    local x = _teardown_x_of(obj)
    if not x or math.abs(x) >= TEARDOWN_OFF_TABLE_X then
        return
    end
    if not (Bridge._pool_taken and Bridge._pool_taken[guid]) then
        _teardown_destroy_guid(ctx, guid, "standees_destroyed")
        return
    end
    if not pool then
        ctx.left[guid] = true
        ctx.pool_left = (ctx.pool_left or 0) + 1
        return
    end
    -- S193 (6.4): "RSS_Model" back before the model goes into the pool (the
    -- author's precon setup counts bag contents by that description).
    if Bridge.unlabel_standee then
        pcall(Bridge.unlabel_standee, obj)
    end
    local ok = pcall(function()
        pool.putObject(obj)
    end)
    if ok then
        ctx.bagged[guid] = true
        ctx.counts.standees = (ctx.counts.standees or 0) + 1
        -- Back in the pool: no longer the pool's model OUT on the table (N2).
        Bridge._pool_taken[guid] = nil
    else
        ctx.left[guid] = true
        ctx.bag_failed = (ctx.bag_failed or 0) + 1
    end
end

---Sweep 3: standees. Runs after sweep 2, so an unpacked (tracked) standee has
---already been destroyed and is skipped here. Three doors: a unit's bound model
---(`State.units[*].guid` -- the ORDER pin: State.init() wipes it -- skipped
---when it IS the unit's card, `guid == card_guid`), a claimed model
---(`Bridge._claimed_standee_return`), and any standee still carrying an engine
---`origin:` GMNotes marker -- which `Setup.place_models` AND
---`Bridge.take_standee_from_pool` (the tray slot) both write, so a model whose
---unit is long gone is still recognisable. What happens to each one is
---`_teardown_standee`'s call: bag if pool-taken, destroy otherwise.
---
---Not `Bridge.return_standee_to_origin`: with an origin marker that only MOVES
---the model back to its tray slot, and without a pool it DESTROYS it.
---
---If the Miniature Pool does not resolve (or a `putObject` fails), pool-taken
---models are LEFT ON THE TABLE -- never destroyed, they belong to the pool --
---and one amber line says so. Their `Bridge._pool_taken` entries are KEPT, so
---the second reset of a PLAY AGAIN chain (which runs the reset twice) still
---recognises them instead of destroying them as strays (S46 fix round 2, N2).
---Entries are pruned here only for a model this pass bagged, or one whose GUID
---no longer resolves at all.
---
---⚠️ `Bridge._pool_taken` IS NOT PERSISTED ACROSS A VM RELOAD (ruling, S46 fix
---round 2, N3). On a restored save, models that came from the pool are
---DESTROYED rather than bagged, and the pool shrinks by that many until the
---Workshop mod is reloaded (which the user does between sessions).
local function _sweep_pool_standees(ctx)
    local pool_guid = Config.GUIDS and Config.GUIDS.miniature_pool
    local ok_pool, pool = pcall(getObjectFromGUID, pool_guid)
    if not ok_pool then
        pool = nil
    end
    for _, unit in pairs(State.units or {}) do
        if type(unit) == "table" and unit.guid ~= unit.card_guid then
            _teardown_standee(ctx, pool, unit.guid)
        end
    end
    for guid in pairs((Bridge and Bridge._claimed_standee_return) or {}) do
        _teardown_standee(ctx, pool, guid)
    end
    if Bridge and Bridge.is_standee_object then
        for _, obj in ipairs(getAllObjects() or {}) do
            local guid = _teardown_guid_of(obj)
            if guid and not _teardown_done(ctx, guid) and Bridge.is_standee_object(obj) then
                local ok_n, notes = pcall(function()
                    return obj.getGMNotes()
                end)
                if ok_n and type(notes) == "string" and notes:find("origin:", 1, true) then
                    _teardown_standee(ctx, pool, guid)
                end
            end
        end
    end
    -- Prune records whose model is gone for good (bagged ones were pruned as
    -- they were bagged). A model left on the table keeps its record.
    for guid in pairs(Bridge._pool_taken or {}) do
        local ok_r, obj = pcall(getObjectFromGUID, guid)
        if ok_r and not obj then
            Bridge._pool_taken[guid] = nil
        end
    end
    if printToAll and (ctx.pool_left or 0) > 0 then
        printToAll("[Setup] Teardown: Miniature Pool not found -- pool standees left on the table", { 1, 0.7, 0.3 })
    end
    if printToAll and (ctx.bag_failed or 0) > 0 then
        printToAll(
            "[Setup] Teardown: "
                .. tostring(ctx.bag_failed)
                .. " pool standee(s) could not be put back in the Miniature Pool -- left on the table",
            { 1, 0.7, 0.3 }
        )
    end
end

---Sweep 4: cards nothing tracked as a clone, by GUID -- dealt hand cards and
---`!give` cards (`Bridge._card_owners`), each unit's deployed-row card
---(`card_guid`), docked items (`attachment_guids`), its relic card
---(`relic_card_guid`), each seat's current deck (`Bridge._deck_guids`) -- and
---whatever Card / Deck still sits in either hand zone. The hand-zone walk reads
---each entry's GUID first and skips what this pass already destroyed or bagged
---before reading `.type`.
local function _sweep_untracked_cards(ctx)
    for guid in pairs((Bridge and Bridge._card_owners) or {}) do
        _teardown_destroy_guid(ctx, guid, "cards")
    end
    for _, unit in pairs(State.units or {}) do
        if type(unit) == "table" then
            _teardown_destroy_guid(ctx, unit.card_guid, "cards")
            for _, g in pairs(unit.attachment_guids or {}) do
                _teardown_destroy_guid(ctx, g, "cards")
            end
            _teardown_destroy_guid(ctx, unit.relic_card_guid, "cards")
        end
    end
    for _, g in pairs((Bridge and Bridge._deck_guids) or {}) do
        _teardown_destroy_guid(ctx, g, "cards")
    end
    for _, zone_guid in pairs((Bridge and Bridge._hand_zone_guids) or {}) do
        local ok_z, zone = pcall(getObjectFromGUID, zone_guid)
        if ok_z and zone then
            local ok_o, objs = pcall(function()
                return zone.getObjects()
            end)
            if ok_o and type(objs) == "table" then
                for _, obj in ipairs(objs) do
                    local guid = _teardown_guid_of(obj)
                    if guid and not _teardown_done(ctx, guid) then
                        local ok_t, t = pcall(function()
                            return obj.type
                        end)
                        if ok_t and (t == "Card" or t == "Deck") then
                            _teardown_destroy_guid(ctx, guid, "cards")
                        end
                    end
                end
            end
        end
    end
end

---Sweep 5: Card / Deck objects sitting on a seat's anchors -- the discard and
---banish piles (`Bridge.pile_anchor`) and the deck / legacy / seeker slots
---(ASSET_POSITIONS) -- through `Bridge.card_objects_at_anchor`, the SAME finder
---`Bridge.pile_card_names` reads, told to skip what this pass already destroyed
---or bagged. This is what `populate_decks_from_table` (which scans every
---Deck/Card by z) would otherwise absorb into game 2, and it catches a deck that
---collapsed to a lone card whose handle no list holds.
local function _sweep_piles(ctx)
    if not (Bridge and Bridge.card_objects_at_anchor) then
        return
    end
    local anchors = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        for _, which in ipairs({ "discard", "banish" }) do
            local base = Bridge.pile_anchor and Bridge.pile_anchor(pk, which)
            if base then
                table.insert(anchors, base)
            end
        end
    end
    for _, color in ipairs({ "Red", "Blue" }) do
        for _, slot in ipairs({ "deck", "legacy", "seeker" }) do
            local entry = ASSET_POSITIONS[color] and ASSET_POSITIONS[color][slot]
            if entry then
                table.insert(anchors, entry.position)
            end
        end
    end
    for _, base in ipairs(anchors) do
        local skip = {}
        for g in pairs(ctx.destroyed) do
            skip[g] = true
        end
        for g in pairs(ctx.bagged) do
            skip[g] = true
        end
        for _, hit in ipairs(Bridge.card_objects_at_anchor(base, skip)) do
            _teardown_destroy_guid(ctx, _teardown_guid_of(hit.obj), "piles")
        end
    end
end

---Sweep 6: placed terrain (`State.terrain_pieces`), terrain still in a tray
---(`State.terrain_trays`), and the husks game 1 tracked (`State.husks`,
---`State.husk_tray` keys) -- the husks are normally tracked clones already
---(sweep 2), this is the door for a game restored from a save, where the
---module-local clone list died with the previous VM.
local function _sweep_terrain_and_husks(ctx)
    for _, piece in pairs(State.terrain_pieces or {}) do
        if type(piece) == "table" then
            _teardown_destroy_guid(ctx, piece.guid, "terrain")
        end
    end
    for _, tray in pairs(State.terrain_trays or {}) do
        if type(tray) == "table" then
            for _, entry in pairs(tray) do
                if type(entry) == "table" then
                    _teardown_destroy_guid(ctx, entry.guid, "terrain")
                end
            end
        end
    end
    for _, husk in pairs(State.husks or {}) do
        if type(husk) == "table" then
            _teardown_destroy_guid(ctx, husk.guid, "husks")
        end
    end
    for guid in pairs(State.husk_tray or {}) do
        _teardown_destroy_guid(ctx, guid, "husks")
    end
end

---Sweep 7: the battlefield's buttons. `Setup.create_deployment_buttons` adds
---four corner pickers every time the deployment-zone prompt renders and only a
---zone CLICK clears them, so a game that ended with the prompt open (or that
---re-rendered it) leaves them on the tile. Same pair the zone click uses:
---clearButtons, then main.lua's global `create_battlefield_debug_buttons` puts
---the persistent debug set back.
local function _sweep_battlefield_buttons(ctx)
    local ok_bf, battlefield = pcall(getObjectFromGUID, Config.GUIDS and Config.GUIDS.battlefield)
    if not ok_bf or not battlefield then
        return
    end
    local ok = pcall(function()
        battlefield.clearButtons()
    end)
    if ok and create_battlefield_debug_buttons then
        pcall(create_battlefield_debug_buttons)
    end
    ctx.buttons = ok
end

---Destroy the previous game's physical objects. The first step of
---`Setup.reset_for_new_game` after the unit buttons come off, and it MUST stay
---ahead of `Terrain.reset`, `State.init()` and `Bridge.reset_session_caches`:
---it reads state those wipe (`State.units`, `State.terrain_pieces`,
---`State.terrain_trays`, `State.husks`, `State.husk_tray`, `Bridge._card_owners`,
---`Bridge._claimed_standee_return`, `Bridge._deck_guids`,
---`Config.GUIDS.relic_deck_active`, the two `*_tracker_active` and
---`initiative_token_active`).
---(`Bridge._pool_taken` is read too but is NOT wiped by the reset -- the
---teardown prunes it itself; see `_sweep_pool_standees`.)
---
---No-op headless (no `getAllObjects` / `destroyObject` / `getObjectFromGUID`).
---Idempotent: `confirmPlayAgain` then `start_standard` runs the reset twice, and
---the second call finds nothing to destroy. Never throws: every TTS touch is
---pcall'd. KEPT on purpose: pile labels, the bid zones, the hand zones (all
---re-used by name / GUID), and anything off-table or in the refusal set.
---
---Emits ONE `[Setup] Teardown` beacon with per-sweep counts. Sweep 3 may add up
---to two amber lines, each only when a pool-taken model was actually LEFT on the
---table (each such model counted once): "Miniature Pool not found -- pool
---standees left on the table" when the pool does not resolve, and "N pool
---standee(s) could not be put back in the Miniature Pool" when a putObject fails.
function Setup.teardown_previous_game()
    if not getAllObjects or not destroyObject or not getObjectFromGUID then
        return
    end
    local ctx = {
        refuse = _teardown_refusal_set(),
        destroyed = {},
        bagged = {},
        left = {},
        counts = {},
        buttons = false,
    }
    local sweeps = {
        _sweep_relic_family,
        _sweep_tracked_clones,
        _sweep_active_trackers,
        _sweep_pool_standees,
        _sweep_untracked_cards,
        _sweep_piles,
        _sweep_terrain_and_husks,
        _sweep_battlefield_buttons,
    }
    for _, sweep in ipairs(sweeps) do
        -- One sweep's fault must not strand the rest (or the reset after us).
        local ok, err = pcall(sweep, ctx)
        if not ok and printToAll then
            printToAll("[Setup] Teardown sweep failed: " .. tostring(err), { 1, 0.3, 0.3 })
        end
    end
    local c = ctx.counts
    if printToAll then
        printToAll(
            string.format(
                "[Setup] Teardown of the previous game: relics=%d clones=%d standees_bagged=%d "
                    .. "standees_destroyed=%d cards=%d piles=%d terrain=%d husks=%d buttons=%s",
                c.relics or 0,
                c.clones or 0,
                c.standees or 0,
                c.standees_destroyed or 0,
                c.cards or 0,
                c.piles or 0,
                c.terrain or 0,
                c.husks or 0,
                ctx.buttons and "reset" or "none"
            ),
            { 0.7, 0.9, 1 }
        )
    end
end

---Wipe everything a NEW GAME must not inherit. The single entry point.
---
---THE BUG THIS EXISTS FOR, measured live in TTS: `State.init()`'s only
---production caller is `onLoad`, and the mod's start chain (game-mode button →
---seeker select → confirm → "Start the Game") cleared nothing. A unit and a husk
---left over from a previous game were still present after the entire chain, and
---`State.round` was still 6 -- the new game began on round 6. Not a bot-only
---concern: any human who finishes a game and starts another without reloading
---the save gets the previous game's board.
---
---🔴 THE EVENT BUS IS RESTORED, NEVER `Events.reset()`. A bare reset destroys
---the module-load subscriptions and the engine stops working -- no
---phase-change listeners, no placement UI, no spell cleanup. Restoring the
---pristine snapshot re-arms exactly those AND drops the per-unit / per-cast
---handlers that otherwise leak one set per defeated unit for the life of the
---session (reported at 600 cumulative defeats: a 600× `Events.fire` slowdown --
---that figure is inherited from the S35 brief, not re-measured here). The
---mechanism is the same `Events.snapshot`/`Events.restore` pair
---`lua/test_harness.lua` already uses to keep `push_and_test` from eating the
---live session's listeners.
---
---With no snapshot captured (a spec, or a reset somehow reached before onLoad)
---the bus is LEFT ALONE. Wiping it on the strength of a missing snapshot would
---turn "we don't know what pristine was" into "there is no engine".
---
---WHAT IS DELIBERATELY NOT CLEARED: session debug instrumentation --
---`Combat._die_override` / `_die_override_persist`, `Bidding._die_roll_fn`,
---`State._decision_auto_resolver`, `State._on_pending_decision`. These are
---install-once hooks belonging to whoever is driving the VM, not to the game;
---the same reasoning already exempts the last two from `State.init()` (see
---spec/s35_prestage3_spec.lua's MG-4 EXEMPT table). A driver who wants a rigged
---die across a game start keeps it. And, since S49 (CA-5), the bot roster
---`State.bot_players`: `State.init()` clears it, so step 3 below carries it
---across the call by hand -- a bot marks the roster ONCE per session, and
---game 2 must not reseat the human as the bot (RP-9).
---
---WHAT IT CANNOT CLEAR, and what covers that instead: WORK ALREADY SCHEDULED.
---`Wait` has no cancel, so a tail the finished game parked (the relic take, the
---per-seat deck unpack, the bid-reveal pause) is going to run whatever this
---function does. `State.init()` mints a new `State._game_epoch` and those tails
---capture it at schedule time -- see `State.epoch_guard` for the three that were
---measured completing into the reset state, and for which deferred work is
---judged flow rather than presentation.
---
---⚠️ A PENDING DECISION IS DROPPED WITHOUT ITS `on_refused`, and this is the one
---place in the engine that does that. `State.init()` assigns
---`pending_decision = nil` directly rather than going through
---`State.clear_pending_decision`, so an open `Events.drain_continuations` never
---reaches its terminal -- measured: `on_refused` did not run, and neither did
---the drain terminal. That sidesteps the project invariant "on_refused advances
---a blocked continuation exactly once", and it is safe HERE only because the
---whole game is being discarded and every stash such a terminal could reach is
---cleared by this same pass. Do NOT "fix" it by adding a refusal: that would
---re-enter a dead game's flow, against state that no longer exists.
---
---PHYSICAL OBJECTS (S46): step 0 is `Setup.teardown_previous_game()`, which
---destroys the previous game's relic family, clones, cards, piles, terrain and
---husks and bags pool-sourced standees (audit CA-7 as a class -- see its doc
---block). Until S46 this was a logical reset only and game 1's objects stayed on
---the table for game 2's scanners to read. The free-position target marker is
---still swept separately, by name, below -- it is an ANSWER TOKEN, and the sweep
---has a second caller in main.lua's onLoad.
---The setup scan of the relic display gave up short (seen once, 2026-12-13: 2 of
---4; cause not known). Records the debt as the count of relics the engine lists,
---so a later try can tell whether one has left since.
function Setup.note_relic_scan_gave_up()
    Setup._relic_rescan_owed = #(State.relic_display or {}) + #(State.relic_deck or {})
end

---Scan the relic display again when the setup scan gave up. The table is read
---only while no relic has left the display or the deck: after that the engine's
---lists are the authority and the debt is dropped.
---@return boolean recovered true when this call found the whole display
function Setup.retry_relic_display_scan()
    local owed = Setup._relic_rescan_owed
    if not owed or not (Bridge and Bridge.discover_relic_display) then
        return false
    end
    if #(State.relic_display or {}) + #(State.relic_deck or {}) ~= owed then
        Setup._relic_rescan_owed = nil
        return false
    end
    local found = Bridge.discover_relic_display(true)
    local size = Config and Config.RELIC_DISPLAY_SIZE
    if type(found) ~= "number" or found ~= size then
        return false
    end
    Setup._relic_rescan_owed = nil
    if printToAll then
        printToAll("[Setup] Relic display found on a later scan: all " .. tostring(size) .. " cards.", { 0.6, 0.8, 1 })
    end
    return true
end

function Setup.reset_for_new_game()
    Setup._relic_rescan_owed = nil
    -- 0. 🔴 FIRST, before Terrain.reset, State.init() and
    --    Bridge.reset_session_caches: the teardown finds game 1's objects
    --    THROUGH the state those three wipe (State.units, the terrain and husk
    --    tables, Bridge._card_owners, Bridge._claimed_standee_return). Moved
    --    below State.init() it still runs, still prints its beacon -- and bags
    --    no unit's standee, because State.units is empty by then. Pinned:
    --    spec/s46_teardown_spec.lua (the ORDER example and the call-order spy).
    --
    --    The engine's unit buttons come off FIRST, while their standees are
    --    still live (S46 F3): after the teardown those models are destroyed or
    --    mid-flight into the pool. `Bridge.reset_session_caches` calls the same
    --    function again below, against the now-empty list -- harmless.
    if Bridge and Bridge.clear_unit_buttons then
        pcall(Bridge.clear_unit_buttons)
    end
    Setup.teardown_previous_game()
    Setup.reset_logical_state()
end

---Steps 1-8 of `Setup.reset_for_new_game`: everything but the physical
---teardown. S95 B2 split it out so the hand-over to manual play
---(`Setup.handover_to_manual`) can reset the engine's LOGICAL state while the
---table stays exactly as it is. Touches no game piece: the only objects it
---reaches are the engine's own (unit / target buttons through
---`Bridge.reset_session_caches`, the vector overlays, and the free-position
---target markers through `Phases.destroy_orphan_target_markers`). The bot
---roster is carried across `State.init()` exactly as before; a caller that
---wants it gone clears it afterwards.
function Setup.reset_logical_state()
    -- 1. Per-piece Events subscriptions that are keyed off state we are about to
    --    delete, unregistered while that state can still be walked. Belt-and-
    --    braces ahead of the bus restore below (which drops them wholesale), but
    --    it is what makes this correct even on the no-snapshot path.
    if Terrain and Terrain.reset then
        Terrain.reset()
    end

    -- 1b. A loading overlay still up (Confirm Seekers, then PLAY AGAIN or a
    --     hand-over before the unpack finished): its unpack chain is now
    --     abandoned by the epoch gate and would never hide it.
    if Loading and Loading.cancel then
        Loading.cancel()
    end
    -- S351: the Decks screen (open, loading or at Start) belongs to the game being discarded.
    if DecksUI and DecksUI.reset then
        DecksUI.reset()
    end

    -- 2. The bus. Everything registered after onLoad's capture goes.
    if Setup._pristine_events and Events and Events.restore then
        Events.restore(Setup._pristine_events)
    end

    -- 3. Engine state. State.init() is the authority on the field list, and
    --    spec/s35_prestage3_spec.lua's "MG-4 State field hygiene" scan fails the
    --    suite if any State.<field> written anywhere in lua/ lacks a home there
    --    -- so this one call is guaranteed complete by test, not by inspection.
    --
    --    S49 (CA-5): the bot roster is carried ACROSS the init. `State.init`
    --    clears it -- right for onLoad, where a fresh VM has no session yet --
    --    but this reset runs inside a session, and who is driving a seat is a
    --    property of that session, not of the game being discarded. Without
    --    this, game 2 in the same VM got RP-9 back: the first prompt routed to
    --    the bot seat reseated the human as the bot and showed them its hand.
    local bot_players = State.bot_players
    -- S152: the remote roster rides with the bot roster (a session property).
    local remote_players = State.remote_players
    -- S97 review MAJOR-2: a standee mid-glide is locked; the hand-over to
    -- manual play keeps the table as it is, so unlock every bound standee
    -- while State.units can still name them.
    if Bridge and Bridge.unlock_unit_standees then
        pcall(Bridge.unlock_unit_standees)
    end
    State.init()
    State.bot_players = bot_players or {}
    State.remote_players = remote_players or {}

    -- 4. Module-owned per-game tables. Each has an existing reset; where the
    --    module offers none, the table is cleared explicitly and named.
    if EffectRegistry and EffectRegistry.reset then
        -- Also puts the engine-wide generic Knockback handler back, which is why
        -- this must run AFTER the bus restore rather than before it.
        EffectRegistry.reset()
    end
    if Engagement and Engagement.reset then
        Engagement.reset()
    end
    if Spells and Spells.reset then
        Spells.reset()
    end
    if SpellsSwift and SpellsSwift.clear_open_reaction then
        SpellsSwift.clear_open_reaction()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    if ResolutionStack and ResolutionStack.clear_stranded then
        -- The loud production clear, not ResolutionStack.reset() (test-only by
        -- its own doc block). A non-zero return prints an orange chat line,
        -- which is exactly right: a frame still open at a game boundary is an
        -- engine bug in the game that just ended.
        ResolutionStack.clear_stranded("new game")
    end

    -- 5. Module-locals written during play that nothing re-initialises. This is
    --    the class the whole bug belongs to; each one was verified to have no
    --    other reset path.
    if Actions then
        Actions._saved_activation = nil
    end
    if Phases then
        Phases._action_mode = nil
        Phases._move_continuation = nil
        -- The six holders _action_mode is the partner half of. Four have
        -- writers and no readers and the two that ARE read are double-gated on
        -- _action_mode, so clearing one and not the others was drift risk
        -- rather than a live defect -- except _pending_position_spell, whose
        -- `marker` field is a live spawned object (see the sweep below).
        Phases._pending_position_spell = nil
        Phases._pending_position_skill = nil
        Phases._pending_reforge_skill = nil
        Phases._pending_discard_spell_skill = nil
        Phases._pending_necromancy_skill = nil
        Phases._pending_call_spellbound_skill = nil
        if Phases.reset_reprompt_bounds then
            Phases.reset_reprompt_bounds()
        end
        -- 🔴 The one PHYSICAL object in this block. main.lua's onLoad sweeps
        -- orphaned free-position markers because a reload strands them; a new
        -- game in the same VM never reaches onLoad, and main.lua's drop door
        -- matches the answer token BY NAME, so game 1's orphan would answer
        -- game 2's free-position prompt. One sweep, two callers.
        if Phases.destroy_orphan_target_markers then
            Phases.destroy_orphan_target_markers()
        end
    end
    -- S179: Answer the Call's drag / hand-off records and any tagged model.
    if Spells and Spells.sweep_stranded_unit_standees then
        Spells.sweep_stranded_unit_standees()
    end
    if Combat then
        -- One-shot die waiters keyed by seat. A leftover fires a callback from
        -- the finished game the first time anyone randomizes a d20 in the new
        -- one. (Combat._die_override is NOT touched -- see the block above.)
        Combat._roll_waiters = {}
    end
    if Bridge and Bridge.reset_session_caches then
        Bridge.reset_session_caches()
    end
    -- S193 review R-RG2: the activated-marker tracker names the last game's
    -- standees (and a known-clear entry would skip the sweep a re-used model
    -- needs). Forgotten beside the bridge caches, for both callers (a new
    -- game, the manual hand-over).
    if HudCompat and HudCompat.reset_labels then
        HudCompat.reset_labels()
    end

    -- 6. Prompt UI. hide() takes the panel and the seat badge down and clears
    --    the relic-claim sub-step; reset_pending_confirms drops a confirm dialog
    --    latched open by a game that ended mid-answer, which main.lua's drop
    --    handlers read as a routing gate; reset_action_panels takes down the
    --    three action-HUD panels hide() does NOT cover (they are re-surfaced
    --    only by _show_action_choose_action, so folding them into hide() would
    --    blank them mid-activation); reset_seat_cue re-arms the hand-off toast,
    --    which hide() deliberately does not (it runs on every resolve).
    if UI_Decision then
        if UI_Decision.hide then
            UI_Decision.hide()
        end
        if UI_Decision.reset_pending_confirms then
            UI_Decision.reset_pending_confirms()
        end
        if UI_Decision.reset_action_panels then
            UI_Decision.reset_action_panels()
        end
        if UI_Decision.reset_seat_cue then
            UI_Decision.reset_seat_cue()
        end
    end
    -- The game-over overlay is menu-adjacent rather than engine state, but it
    -- names the game that just ended, so it belongs to the thing being
    -- discarded. It used to be taken down by `confirmPlayAgain` alone -- fine
    -- while that was the only route to a reset, and wrong the moment this
    -- became a public entry point the bridge and a Stage-3 bot loop call
    -- directly. `confirmPlayAgain` keeps its playAgainPanel /
    -- deckNewSpawnerPanel writes: those are menu chrome, not game state.
    if UI and UI.setAttribute then
        UI.setAttribute("gameOverOverlay", "active", "false")
        -- S95 review F9: the manual-play confirm names the game it would hand
        -- over, so it goes with that game (a top-level panel, not in engineHud).
        UI.setAttribute("engineManualConfirm", "active", "false")
    end
    if UI_Engine then
        UI_Engine._manual_confirm_epoch = nil
    end

    -- 7. Placement LAST of the state writers: Placement.reset() builds a richer
    --    State.placement than State.init() does (`completed` and `_drops_open`,
    --    the reload guard and the drop gate), so running it before init() would
    --    hand the new game init()'s thinner table. It also re-registers its own
    --    two halo listeners, de-duped against the ones the bus restore just put
    --    back.
    if Placement and Placement.reset then
        Placement.reset()
    end

    -- 8. The partner State.init() itself requires. init() hard-sets
    --    State.hot_seat = true as the PRE-DETECTION default, and
    --    Bridge.refresh_hot_seat's doc block names the invariant in as many
    --    words: it must be re-run on EVERY path that calls init(), or a genuine
    --    two-human game is silently dropped back into hot-seat mode and every
    --    per-seat gate in lua/ui.lua is disarmed. It named two callers
    --    (main.lua's onLoad, Setup.commit_start_game); this is the third.
    --    Swallows its own failures and announces only on a change, so it is
    --    called bare here exactly as it is there.
    if Bridge and Bridge.refresh_hot_seat then
        Bridge.refresh_hot_seat()
    end

    if UI_Engine and UI_Engine.update then
        UI_Engine.update()
    end
end

-- ============================================================
-- S95 B2: hand a game in progress over to manual play (ruling R-9)
-- ============================================================
--
-- One-way and mid-game. The TABLE stays exactly as it is -- standees, cards in
-- hands / decks / piles / under standees, terrain, husks, relics, dice,
-- trackers. Only the engine's own layer goes: its prompts, its buttons on
-- standees, cards and the battlefield, its helper objects (pile labels, the bid
-- ScriptingTrigger, the free-position target markers), its vector overlays and
-- its locks. Then its LOGICAL state is reset (`Setup.reset_logical_state`), so
-- a later engine game in the same VM starts clean. `EngineMode.handover_to_manual`
-- is the caller; it owns the refusals, the author's variables and the switch.
--
-- WHAT IS UNLOCKED, AND WHY ONLY THAT. Read from every `setLock(true)` in lua/:
--   * deployed-row unit cards, docked items and relic cards under standees,
--     the four relic display cards, the Initiative token -- Bridge relocks each
--     one 60 frames after moving it (`Bridge._lock_after_frames`); the author's
--     hand-played Clash locks none of them;
--   * husks -- Placement locks each one it places; the author's setupBasic
--     clones them with `setLock(false)` and never locks them.
-- Deliberately LEFT locked: terrain tiles and the two Mastery Trackers. The
-- author's own Clash locks both (chooseDeploymentZone locks every Tile in the
-- main zone; setupBasic locks the trackers 4 s after cloning them), so a
-- hand-played game has them locked too. The engine locks a unit standee only
-- while a move GLIDES it (S97/S98, Bridge.move_standee_along, 0.35 + 1.5 s a
-- move, longer with a queue): step 0 settles those walks unlocked, and
-- `Bridge.unlock_unit_standees` (reset_logical_state) and the onLoad
-- `Bridge.reconcile_unit_standees` sweep cover the rest.

---Frames after the hand-over when the unlock pass runs a second time. Every
---deferred relock in lua/ fires within 60 frames of its move
---(`Bridge._lock_after_frames`, Placement's husk tail at 20 / 30), so a move
---the engine made just before the click would otherwise lock its object again.
Setup.HANDOVER_RELOCK_FRAMES = 90

---The names the two physical Mastery Trackers carry (the author's setupBasic
---finds them by the same names).
Setup.TRACKER_NAMES = { Red = "Mastery Tracker (Red)", Blue = "Mastery Tracker (Blue)" }

---The object for a GUID, or nil. Never throws.
---@param guid any
---@return table|nil
function Setup._handover_obj(guid)
    if type(guid) ~= "string" or guid == "" or not getObjectFromGUID then
        return nil
    end
    local ok, obj = pcall(getObjectFromGUID, guid)
    if ok and obj then
        return obj
    end
    return nil
end

---An object's name, or nil. Never throws.
---@param obj table
---@return string|nil
function Setup._handover_name(obj)
    local ok, name = pcall(function()
        return obj.getName()
    end)
    if ok and type(name) == "string" then
        return name
    end
    return nil
end

---The physical Mastery Tracker of one colour: the clone `start_standard` made
---(`Config.GUIDS.*_tracker_active`) when it still resolves AND carries the
---tracker's name, else the on-table object of that name. `Config.GUIDS` is not
---saved, so after a reload the key holds a config.lua default (a stale save
---GUID) and the name scan is what finds it. nil when there is none.
---@param color string "Red" | "Blue"
---@return table|nil
function Setup.find_mastery_tracker(color)
    local want = Setup.TRACKER_NAMES[color]
    if not want then
        return nil
    end
    local key = (color == "Red") and "red_tracker_active" or "blue_tracker_active"
    local obj = Setup._handover_obj(Config and Config.GUIDS and Config.GUIDS[key])
    if obj and Setup._handover_name(obj) == want then
        return obj
    end
    if not getAllObjects then
        return nil
    end
    local ok_all, all = pcall(getAllObjects)
    if not ok_all or type(all) ~= "table" then
        return nil
    end
    for _, o in ipairs(all) do
        if Setup._handover_name(o) == want then
            local x = _teardown_x_of(o)
            if x and math.abs(x) < TEARDOWN_OFF_TABLE_X then
                return o
            end
        end
    end
    return nil
end

---Write echo and mastery into a physical Mastery Tracker. The engine never
---touches the trackers during play (measured: no tracker write anywhere in
---lua/), so at the hand-over they still show what setup left on them.
---
---The tracker's own script (mod_extracts/mastery_tracker_script.lua) keeps
---each value as two digits, `count_left_*` (tens) and `count_right_*` (units),
---each 0..9, and draws them on buttons 0..3 (left echo, right echo, left
---mastery, right mastery). Its click handlers read those variables, so a
---setVar plus a label repaint leaves it exactly as if it had been clicked to
---that value. Values are clamped to 0..99, the tracker's range.
---@param obj table
---@param echo any
---@param mastery any
---@return boolean ok every write landed
function Setup.write_mastery_tracker(obj, echo, mastery)
    if not obj then
        return false
    end
    local function clamp(v)
        v = math.floor(tonumber(v) or 0)
        return math.max(0, math.min(99, v))
    end
    local e, m = clamp(echo), clamp(mastery)
    local digits = {
        { var = "count_left_echo", value = math.floor(e / 10) },
        { var = "count_right_echo", value = e % 10 },
        { var = "count_left_mastery", value = math.floor(m / 10) },
        { var = "count_right_mastery", value = m % 10 },
    }
    local all_ok = true
    for i, d in ipairs(digits) do
        local ok_v = pcall(function()
            obj.setVar(d.var, d.value)
        end)
        local ok_b = pcall(function()
            obj.editButton({ index = i - 1, label = tostring(d.value) })
        end)
        all_ok = all_ok and ok_v and ok_b
    end
    return all_ok
end

---Read, from State and Bridge, everything the hand-over must reach on the
---table -- BEFORE the logical reset wipes the tables that name it.
---@return table ctx { round, standees, unlock, labels, zones, trackers }
function Setup._handover_collect()
    local ctx =
        { round = tonumber(State.round) or 1, standees = {}, unlock = {}, labels = {}, zones = {}, trackers = {} }
    local seen = {}
    local function add_unlock(guid)
        if type(guid) == "string" and guid ~= "" and not seen[guid] then
            seen[guid] = true
            table.insert(ctx.unlock, guid)
        end
    end
    for _, unit in pairs(State.units or {}) do
        if type(unit) == "table" then
            if type(unit.guid) == "string" and unit.guid ~= "" then
                table.insert(ctx.standees, unit.guid)
            end
            add_unlock(unit.card_guid)
            for _, g in pairs(unit.attachment_guids or {}) do
                add_unlock(g)
            end
            add_unlock(unit.relic_card_guid)
        end
    end
    for _, husk in pairs(State.husks or {}) do
        if type(husk) == "table" then
            add_unlock(husk.guid)
        end
    end
    for guid in pairs(State.husk_tray or {}) do
        add_unlock(guid)
    end
    for _, g in pairs(State.relic_display_guids or {}) do
        add_unlock(g)
    end
    if Bridge and Bridge.find_initiative_token then
        local ok, tok = pcall(Bridge.find_initiative_token)
        if ok and tok then
            add_unlock(_teardown_guid_of(tok))
        end
    end
    local zone_seen = {}
    for _, g in pairs((Bridge and Bridge._pile_label_guids) or {}) do
        if type(g) == "string" then
            table.insert(ctx.labels, g)
        end
    end
    for _, g in pairs((Bridge and Bridge._bid_zone_guids) or {}) do
        if type(g) == "string" and not zone_seen[g] then
            zone_seen[g] = true
            table.insert(ctx.zones, g)
        end
    end
    for _, pk in ipairs({ "player1", "player2" }) do
        local p = State.players and State.players[pk]
        if p and Setup.TRACKER_NAMES[p.color] then
            ctx.trackers[p.color] = { echo = p.echo, mastery = p.mastery }
        end
    end
    return ctx
end

---Unlock each GUID that still resolves. Never throws.
---@param guids string[]
---@return integer unlocked
function Setup._handover_unlock(guids)
    local n = 0
    for _, g in ipairs(guids) do
        local obj = Setup._handover_obj(g)
        if obj and pcall(function()
            obj.setLock(false)
        end) then
            n = n + 1
        end
    end
    return n
end

---The physical-safe half of the hand-over. Removes the engine's layer, resets
---its logical state, and returns what `EngineMode.handover_to_manual` needs for
---the author's variables. Never destroys a game piece: the only objects it
---destroys are the pile labels, the bid ScriptingTrigger (both spawned by
---Bridge) and the free-position target markers (spawned by Phases).
---@return table result { round, trackers = { Red = obj|nil, Blue = obj|nil }, unlocked }
function Setup.handover_to_manual()
    -- 0. S97 verifier N3: a move animating at the click would leave its
    --    standee mid-route (the table is kept as it is). Settle every live
    --    walk on the engine's position, unlocked, before anything is reset.
    if Bridge and Bridge.settle_standee_walks then
        pcall(Bridge.settle_standee_walks)
    end
    local ctx = Setup._handover_collect()

    -- 1. The engine's buttons. The activation / target / claim / relic-select
    --    buttons come off in step 5 (reset_logical_state ->
    --    Bridge.reset_session_caches -> Bridge.clear_unit_buttons). Here: the
    --    engine's "activated" marker label on each standee (the model's own
    --    Activated condition is the mod's and stays), and every battlefield
    --    button (the deployment-zone pickers and the dev buttons; main.lua
    --    re-creates the dev set only with the engine on).
    if HudCompat and HudCompat._paint_activated_label then
        for _, g in ipairs(ctx.standees) do
            local obj = Setup._handover_obj(g)
            if obj then
                pcall(HudCompat._paint_activated_label, obj, false)
            end
        end
    end
    local battlefield = Setup._handover_obj(Config and Config.GUIDS and Config.GUIDS.battlefield)
    if battlefield then
        pcall(function()
            battlefield.clearButtons()
        end)
    end

    -- 2. The engine's helper objects. The GUID caches are emptied so a later
    --    engine game spawns fresh ones (both spawners re-use a cached GUID only
    --    while it resolves, so this is belt-and-braces).
    if destroyObject then
        for _, list in ipairs({ ctx.labels, ctx.zones }) do
            for _, g in ipairs(list) do
                local obj = Setup._handover_obj(g)
                if obj then
                    pcall(destroyObject, obj)
                end
            end
        end
    end
    if Bridge then
        Bridge._pile_label_guids = {}
        Bridge._bid_zone_guids = { player1 = nil, player2 = nil }
    end

    -- 3. The engine's locks, now and once more after every pending relock.
    local unlocked = Setup._handover_unlock(ctx.unlock)
    if Wait and Wait.frames then
        local again = ctx.unlock
        Wait.frames(function()
            Setup._handover_unlock(again)
        end, Setup.HANDOVER_RELOCK_FRAMES)
    end

    -- 4. The physical trackers get State's echo and mastery.
    local trackers = {}
    for color, values in pairs(ctx.trackers) do
        local obj = Setup.find_mastery_tracker(color)
        trackers[color] = obj
        if obj then
            Setup.write_mastery_tracker(obj, values.echo, values.mastery)
        end
    end
    for color in pairs(Setup.TRACKER_NAMES) do
        if trackers[color] == nil then
            trackers[color] = Setup.find_mastery_tracker(color)
        end
    end

    -- 5. Logical reset. A resolution frame open mid-game is NORMAL here (a cast
    --    waiting on a reaction), not the engine bug `clear_stranded`'s orange
    --    line reports, so the stack is emptied quietly first.
    if ResolutionStack then
        ResolutionStack._stack = {}
    end
    -- The bot roster and the vs-Bot mode need no clearing: a hand-over is
    -- refused while either is on. An IDLE driver loop (Blue toggled back to
    -- Human mid-game) is stopped.
    Setup.reset_logical_state()
    if Bot and Bot._running and Bot.stop then
        pcall(Bot.stop)
    end
    if Flow then
        Flow._record = nil
        Flow._bid_settled = nil
        Flow._door_skipped = nil
    end

    -- 6. The engine's screen layer. reset_logical_state already hid the prompt,
    --    the seat badge, the confirm dialogs, the action panels and the
    --    game-over overlay (and onManualPlayConfirm closed the confirm); the
    --    HUD goes here.
    if UI_Engine and UI_Engine.hide then
        pcall(UI_Engine.hide)
    end

    -- 7. Drawings LAST: the overlay hides inside the reset re-render the shared
    --    channel, and Placement's halos / keep-out arcs ride on it too.
    if Global and Global.setVectorLines then
        pcall(Global.setVectorLines, {})
    end

    return { round = ctx.round, trackers = trackers, unlocked = unlocked }
end

-- ============================================================
-- Public API
-- ============================================================

---Start a standard 2-player game. Clones objects, positions them, sets up relics.
function Setup.start_standard()
    -- 🔴 FIRST, before any cloning, and the position is LOAD-BEARING INSIDE THIS
    -- FUNCTION -- not merely relative to the rest of the chain.
    --
    -- THE CONSTRAINT THAT ACTUALLY BITES: Endgame.init_relic_deck runs ~70 lines
    -- below and writes State.relic_display and State.relic_deck, both of which
    -- State.init() wipes. Move this call anywhere past it -- still inside this
    -- function, still long before any deck unpack -- and the new game starts
    -- with an EMPTY relic display and an empty relic deck, so relic dominance is
    -- unreachable for the whole game. Measured under exactly that mutation:
    -- #State.relic_deck 11 -> 0, #State.relic_display 4 -> 0, and the full
    -- busted suite stayed at 5365/0, completely silent. It is pinned now
    -- (spec/s35_new_game_reset_spec.lua, "leaves start_standard with a stocked
    -- relic deck and a four-card display").
    --
    -- The chain-level reason is true as well but is structurally guaranteed and
    -- so cannot be broken by an edit to this function: the decks are unpacked by
    -- Setup.confirm_seeker_selection, a separate function reached by a separate
    -- click, so resetting any later in THAT sense is not something this call
    -- site can do.
    --
    -- Safe against a mid-game press: the game-mode buttons live on `mainMenu`,
    -- which main.lua's onLoad and this function both deactivate for the whole of
    -- a game. The only way back to them is the PLAY AGAIN → Yes pair in
    -- setup_compat.lua, which resets deliberately.
    Setup.reset_for_new_game()

    -- Hide main menu -- and the engine's "Clash vs Bot" button beside it
    -- (S81, BOT-b), which is shown and hidden with the menu.
    UI.setAttribute("mainMenu", "active", "false")
    if UI_Engine and UI_Engine.set_vs_bot_menu then
        UI_Engine.set_vs_bot_menu(false)
    end

    cloned_objects = {}
    relic_deck_obj = nil

    for _, entry in ipairs(SETUP_OBJECTS) do
        local source = getObjectFromGUID(entry.guid) or (entry.old_guid and getObjectFromGUID(entry.old_guid)) or nil
        if source then
            local cloned = source.clone({ position = entry.position })
            cloned.setRotation(entry.rotation)
            table.insert(cloned_objects, cloned)

            -- Track special objects
            if entry.name == "relic_deck" then
                relic_deck_obj = cloned
                Config.GUIDS.relic_deck_active = cloned.getGUID()
            elseif entry.name == "red_tracker" then
                Config.GUIDS.red_tracker_active = cloned.getGUID()
            elseif entry.name == "blue_tracker" then
                Config.GUIDS.blue_tracker_active = cloned.getGUID()
            elseif entry.name == "initiative_token" then
                -- S51 CA-36: the clone the Bridge moves to the initiative
                -- holder (Bridge.find_initiative_token) and the teardown
                -- destroys (_sweep_active_trackers).
                Config.GUIDS.initiative_token_active = cloned.getGUID()
            end
        else
            printToAll("[Setup] Missing object: " .. entry.guid .. " (" .. entry.name .. ")", { 1, 0.3, 0.3 })
        end
    end

    -- Shuffle and display relics. §3.4 says the 4 display cards are
    -- face-up — rotation z=180 flips face-down, so use z=0 here. After
    -- all 4 are placed, kick a Bridge.discover_relic_display pass so the
    -- physical display GUIDs are recorded for the claim flow.
    if relic_deck_obj then
        relic_deck_obj.shuffle()
        -- 🔴 EPOCH-GUARDED (S35 review, F2/R3). This body is deferred five
        -- frames and reads the module upvalue `relic_deck_obj` at CALL time, so
        -- a second game started before it fires takes four MORE cards off the
        -- SECOND game's deck. Driven for real -- start_standard →
        -- confirmPlayAgain → start_standard → elapse frames -- `takeObject`
        -- fired eight times, and game 2's face-up display got eight cards where
        -- §3.4 says four. The take callback is guarded too: it schedules the
        -- discover pass thirty frames further out, which is another window a
        -- reset can land in.
        Wait.frames(
            State.epoch_guard(function()
                local base_pos = relic_deck_obj.getPosition()
                local offset_z = 3
                local taken = 0
                for _ = 1, 4 do
                    relic_deck_obj.takeObject({
                        position = {
                            base_pos.x or base_pos[1],
                            base_pos.y or base_pos[2],
                            (base_pos.z or base_pos[3]) + offset_z,
                        },
                        rotation = { 0, 90, 0 },
                        callback_function = State.epoch_guard(function()
                            taken = taken + 1
                            if taken == 4 then
                                -- Wait a few frames for the cards to settle so
                                -- getName/getPosition reads are reliable.
                                --
                                -- 🔴 AND RE-ARM UNTIL THE SCAN IS WHOLE (S45 fix
                                -- round 2, NB-1). This is the ONLY sync site that
                                -- runs in a live game: the render-time
                                -- re-discovery in
                                -- `Bridge.show_relic_display_buttons` is not
                                -- allowed to sync (mid-claim the board has one
                                -- card in flight and one not yet moved, so it is
                                -- a worse authority than the engine), and
                                -- `Endgame.init_relic_deck`'s own `true` call runs
                                -- BEFORE these four cards exist. The sync is gated
                                -- on finding EXACTLY
                                -- `Config.RELIC_DISPLAY_SIZE`, so one card still
                                -- sliding at attempt 1 -- outside
                                -- RELIC_DISPLAY_SCAN_Z_MIN..MAX, hence uncounted
                                -- -- used to leave `State.relic_display` holding
                                -- `init_relic_deck`'s logical shuffle of four
                                -- UNRELATED relic names for the whole game. Every
                                -- display claim then misses in
                                -- `State.relic_display_guids` and no card ever
                                -- moves: exactly CA-57's symptom. The return value
                                -- was discarded and nothing retried.
                                local attempts = 0
                                local settle_hop
                                settle_hop = function()
                                    if not (Bridge and Bridge.discover_relic_display) then
                                        return
                                    end
                                    attempts = attempts + 1
                                    -- `true` = sync the logical lists from the
                                    -- table. The SECOND of the two setup-only
                                    -- callers allowed to do that (S45; the other
                                    -- is Endgame.init_relic_deck). The four cards
                                    -- have just settled and are the only relics
                                    -- out, so the table is the authority here and
                                    -- nowhere later.
                                    local found = Bridge.discover_relic_display(true)
                                    if type(found) ~= "number" then
                                        found = 0
                                    end
                                    local size = Config and Config.RELIC_DISPLAY_SIZE
                                    -- EXACTLY size (S45 re-review 2): an over-count -- two games' cards
                                    -- on the table, CA-7 -- is NOT a settled display; `>=` treated it
                                    -- as success and printed nothing. It now re-arms to the bound and
                                    -- gives up out loud, naming the count.
                                    if not size or found == size then
                                        return
                                    end
                                    if attempts >= RELIC_SETTLE_ATTEMPTS then
                                        printToAll(
                                            "[Setup] Relic display scan gave up after "
                                                .. tostring(attempts)
                                                .. " attempts: found "
                                                .. tostring(found)
                                                .. " of "
                                                .. tostring(size)
                                                .. " display cards, so State.relic_display still holds the logical "
                                                .. "shuffle and display claims will not move a card (CA-57). "
                                                .. "The scan is tried again later.",
                                            { 1, 0.7, 0.3 }
                                        )
                                        Setup.note_relic_scan_gave_up()
                                        Wait.frames(
                                            State.epoch_guard(function()
                                                Setup.retry_relic_display_scan()
                                            end),
                                            RELIC_LATE_RETRY_FRAMES
                                        )
                                        return
                                    end
                                    -- Re-guarded on every re-arm: this body only
                                    -- ran because its own guard passed, so the
                                    -- epoch it captures now is still this game's.
                                    Wait.frames(State.epoch_guard(settle_hop), RELIC_SETTLE_FRAMES)
                                end
                                Wait.frames(State.epoch_guard(settle_hop), RELIC_SETTLE_FRAMES)
                            end
                        end),
                    })
                    offset_z = offset_z + 3
                end
            end),
            5
        )
    end

    -- Initialize logical relic deck for Endgame module
    if CARD_DB and Endgame and Endgame.init_relic_deck then
        local relic_names = {}
        for name, card in pairs(CARD_DB) do
            if card.card_type == "relic" then
                table.insert(relic_names, name)
            end
        end
        Endgame.init_relic_deck(relic_names)
    end

    -- Placement engine state and the terrain / husk trays are reset by
    -- Setup.reset_for_new_game() at the top of this function -- there used to be
    -- a second copy of both here, and it MASKED the ordering the reset depends
    -- on (Placement.reset() has to run AFTER State.init(), or the new game gets
    -- init()'s thinner State.placement, missing `completed` and `_drops_open`).
    -- Measured: with the duplicate present, swapping that order inside the reset
    -- changed nothing this function could observe. One reset path, one guard.
    --
    -- Trays are populated in parallel as the terrain bags unpack (see the
    -- is_terrain_bag callback below); husks are already on the table and get
    -- captured later in Placement.activate.

    -- Lock trackers after a delay
    Wait.time(function()
        for _, obj in ipairs(cloned_objects) do
            if
                obj.getName and (obj.getName() == "Mastery Tracker (Red)" or obj.getName() == "Mastery Tracker (Blue)")
            then
                obj.lock()
            end
        end
    end, 3)

    -- Clone faction boxes and extras (not seeker boxes — handled by UI)
    local extra_tables = { FACTION_BOXES, VETERAN_EXTRAS, REINFORCEMENT_PACKS }
    for _, tbl in ipairs(extra_tables) do
        for _, entry in ipairs(tbl) do
            local source = getObjectFromGUID(entry.guid)
            if source then
                local cloned = source.clone({ position = entry.position })
                cloned.setRotation(entry.rotation)
                cloned.setLock(false)
                table.insert(cloned_objects, cloned)
            end
        end
    end

    -- Deployment-zone corner buttons are spawned just-in-time when the
    -- `deployment_zone_choice` decision becomes pending (see UI_Decision.
    -- _show_deployment_zone_choice). Spawning at game start would let either
    -- player pick a zone before the setup bid had even resolved.

    -- Reset cameras
    Setup.reset_camera("Red")
    Setup.reset_camera("Blue")

    -- Show seeker selection panel
    seeker_selection = { red = nil, blue = nil }
    Setup.show_seeker_card("red", nil)
    Setup.show_seeker_card("blue", nil)
    UI.setAttribute("seekerPanel", "active", "true")
    Setup.paint_seeker_confirm()
    Setup.schedule_seeker_art_retries()

    printToAll("Select your seekers!", { r = 0.2, g = 1, b = 0.2 })
end

---Show and position the deck spawner for a player color.
---@param player_color string "Red" or "Blue"
---@param kind string|nil "new" for the v14.2.2 New Importer tiles; nil/other = original tiles
function Setup.show_deck_spawner(player_color, kind)
    local spawner_cfg = SPAWNER_POSITIONS[player_color]
    if not spawner_cfg then
        printToAll("[Setup] Unknown player color: " .. tostring(player_color), { 1, 0.3, 0.3 })
        return
    end

    local guid
    if kind == "new" then
        guid = player_color == "Red" and Config.GUIDS.red_new_deck_spawner or Config.GUIDS.blue_new_deck_spawner
    else
        guid = player_color == "Red" and Config.GUIDS.red_deck_spawner or Config.GUIDS.blue_deck_spawner
    end
    local spawner = getObjectFromGUID(guid)
    if spawner then
        spawner.setPosition(spawner_cfg.position)
        spawner.lock()

        -- Move camera to face spawner
        Player[player_color].lookAt({
            position = spawner_cfg.camera,
            pitch = 50,
            yaw = spawner_cfg.yaw,
            distance = 10,
        })
    else
        printToAll("[Setup] Deck spawner not found: " .. guid, { 1, 0.3, 0.3 })
    end
end

---Create 4 deployment zone selection buttons on the battlefield corners.
function Setup.create_deployment_buttons()
    local battlefield = getObjectFromGUID(Config.GUIDS.battlefield)
    if not battlefield then
        return
    end

    -- Blue player chooses zone by default (initiative winner picks who chooses)
    local button_rotation = { 0, 0, 0 }

    -- S244: in a lesson the corners are big labelled X buttons (the plain
    -- 80x80 grey "x" is hard to find for a new player).
    local big = rawget(_G, "Lesson") ~= nil and Lesson.on == true
    for i, pos in ipairs(ZONE_BUTTON_POSITIONS) do
        battlefield.createButton({
            click_function = "onChooseDeploymentZone_" .. i,
            function_owner = Global,
            label = big and "X" or "x",
            position = pos,
            width = big and 220 or 80,
            height = big and 220 or 80,
            font_size = big and 150 or 36,
            font_color = { 0, 0, 0, 1 },
            color = { 0.7, 0.7, 0.7, 0.7 },
            tooltip = "Choose Deployment Zone " .. i,
            rotation = button_rotation,
        })
    end
end

---Diagonal-opposite zone pairing. Mirrors the OPPOSITE_ZONE table in
---bidding.lua (:143) — duplicated rather than shared because bidding.lua's is
---a file-local and neither module can see the other's locals.
local OPPOSITE_ZONE = { [1] = 4, [2] = 3, [3] = 2, [4] = 1 }

---Map a TTS seat colour to a player key.
---
---Only Red and Blue are seats in the standard 2-player setup. Everything else
---(White, Grey, a spectator, an unseated host, a GM) is rejected rather than
---folded into one of them: the two sites that needed this mapping used to
---disagree on WHICH one to fold into. `_route_deployment_zone_click` read
---not-Red as player2 while `Setup.choose_deployment_zone` read not-Blue as
---player1, so a single White click on a zone corner ROUTED as player2 and
---RECORDED as player1 -- two different players from one click.
---@param player_color string|nil TTS player colour
---@return string|nil "player1" for Red, "player2" for Blue, nil otherwise
local function _player_key_for_color(player_color)
    if player_color == "Red" then
        return "player1"
    end
    if player_color == "Blue" then
        return "player2"
    end
    return nil
end

---True when the battlefield already carries validated placements, i.e. it is
---no longer safe to mirror physical objects through the origin.
---
---S25 Stage B / D1: terrain and husk placement now run BEFORE the setup bid.
---`Setup.choose_deployment_zone`'s zone-3/4 branch mirrors every terrain tile
---and husk (`setPositionSmooth{-x, y, -z}`) but does NOT touch
---`State.terrain_pieces` / `State.husks`, so under the new order it would
---leave every engine-side position describing somewhere the piece is not —
---silently invalidating spacing, keep-out and line-of-effect checks for the
---rest of the game.
---@return boolean
local function _board_has_placements()
    if State.terrain_pieces and next(State.terrain_pieces) ~= nil then
        return true
    end
    if State.husks and next(State.husks) ~= nil then
        return true
    end
    if State.placement and State.placement.stage == "done" then
        return true
    end
    return false
end

---Handle deployment zone selection. Rotates battlefield if zones 3 or 4.
---
---LEGACY path. The live flow answers a `deployment_zone_choice` decision
---(`bidding.lua:227-262`) and never reaches here — `_route_deployment_zone_click`
---falls through to this function only when no such decision is pending: a
---stale battlefield button, the debug route, or a reload that dropped
---`pending_decision`. Kept rather than deleted because nothing else performs
---the zone-3/4 battlefield rotation or the terrain lock, so removing it would
---turn those clicks into silent no-ops.
---@param zone_id integer 1-4
---@param player_color string Color of the player who clicked
function Setup.choose_deployment_zone(zone_id, player_color)
    -- Seat gate, belt-and-braces with the identical one in
    -- _route_deployment_zone_click: this function is also reachable from the
    -- debug route and from a direct call, and attributing a spectator's click
    -- to a real player hands out BOTH deployment zones off one stray click.
    local pk = _player_key_for_color(player_color)
    if not pk then
        printToAll(
            "[Setup] "
                .. tostring(player_color)
                .. " is not a player seat -- only Red and Blue choose "
                .. "deployment zones.",
            { r = 1, g = 0.8, b = 0.4 }
        )
        return
    end

    local battlefield = getObjectFromGUID(Config.GUIDS.battlefield)
    if not battlefield then
        return
    end

    local current_rot = battlefield.getRotation()

    -- Determine base rotation for the player
    local base_yaw = 0
    if pk == "player1" then
        base_yaw = 180
    end

    -- Zones 3 and 4 require 180° rotation
    local target_yaw = base_yaw
    if zone_id == 3 or zone_id == 4 then
        target_yaw = (base_yaw + 180) % 360
    end

    -- Refuse the mirror on a populated board. Loud, not silent: a rotation
    -- that quietly does not happen looks like a dead button, and the reason
    -- (it would desync every engine position) is not guessable.
    --
    -- The rotation test comes FIRST, and `frozen` means "a rotation was
    -- suppressed", not "the board is populated". Half the zone picks (Blue + 1
    -- or 2, Red + 3 or 4) resolve to the yaw the battlefield is already at, so
    -- nothing was ever going to move -- and announcing a suppressed mirror
    -- there is a false alarm about board corruption on a no-op. It used to be
    -- computed and printed above this test.
    local rotation_needed = math.abs((current_rot.y or current_rot[2]) - target_yaw) > 1
    local frozen = rotation_needed and _board_has_placements()
    if frozen then
        printToAll(
            "[Setup] Deployment zone "
                .. tostring(zone_id)
                .. " recorded, but the battlefield was NOT "
                .. "rotated: terrain/husks are already placed, and mirroring them would leave every "
                .. "engine-side position pointing somewhere the piece is not.",
            { r = 1, g = 0.7, b = 0.2 }
        )
    end

    -- Rotate battlefield if needed
    if rotation_needed and not frozen then
        battlefield.setRotationSmooth({ 0, target_yaw, 0 })

        -- Rotate terrain tiles and husks
        local zone = getObjectFromGUID(Config.GUIDS.main_zone)
        if zone then
            local objects = zone.getObjects()
            for _, obj in ipairs(objects) do
                local is_terrain = (obj.tag == "Tile" or obj.type == "Tile") and obj.guid ~= Config.GUIDS.battlefield
                local is_husk = obj.getName and obj.getName() == "Husk"
                if is_terrain or is_husk then
                    local rot = obj.getRotation()
                    local pos = obj.getPosition()
                    obj.setRotationSmooth({ rot.x, rot.y + 180, rot.z })
                    obj.setPositionSmooth({ -1 * pos.x, pos.y, -1 * pos.z })
                    if is_terrain then
                        obj.setLock(true)
                    end
                end
            end
        end
    else
        -- Just lock terrain tiles
        local zone = getObjectFromGUID(Config.GUIDS.main_zone)
        if zone then
            local objects = zone.getObjects()
            for _, obj in ipairs(objects) do
                if (obj.tag == "Tile" or obj.type == "Tile") and obj.guid ~= Config.GUIDS.battlefield then
                    obj.setLock(true)
                end
            end
        end
    end

    -- Remove zone selection buttons. clearButtons wipes ALL buttons on the
    -- battlefield, so re-create the persistent debug buttons (Run Tests,
    -- Show Regions, Auto Husks) right after.
    battlefield.clearButtons()
    if create_battlefield_debug_buttons then
        create_battlefield_debug_buttons()
    end

    -- Store chosen zone for State, in the SAME per-player table shape
    -- bidding.lua:232-236 writes. The old bare-integer write
    -- (`State.deployment_zone = zone_id`) is a hard Lua error for every
    -- consumer that indexes it per player — Bridge's zone-arc overlay does
    -- exactly that, and after the D1 reorder that overlay is live while the
    -- zone is being chosen. Bridge._zone_id_for still tolerates the old shape
    -- for saves written by an older build; nothing writes it any more.
    local other_pk = (pk == "player1") and "player2" or "player1"
    if type(State.deployment_zone) ~= "table" then
        State.deployment_zone = {}
    end
    State.deployment_zone[pk] = zone_id
    State.deployment_zone[other_pk] = OPPOSITE_ZONE[zone_id] or ((zone_id == 1) and 2 or 1)
    -- player_key, not a TTS colour: bidding.lua writes a player_key here and
    -- two types in one field is how nobody ever dares read it. NOTE this field
    -- currently has NO readers anywhere in lua/ and is not in State.serialize's
    -- list -- it is written here and at bidding.lua:283/:305 and read nowhere.
    -- Kept (rather than dropped from one of the three writers) so the field
    -- does not acquire two different types the day someone does read it.
    State.deployment_player = pk

    printToAll(player_color .. " chose deployment zone " .. zone_id, { r = 0.2, g = 1, b = 0.2 })
end

---Reset camera to default position for a player color.
---@param player_color string "Red" or "Blue"
function Setup.reset_camera(player_color)
    local yaw = player_color == "Red" and Config.CAMERA.yaw_player1 or Config.CAMERA.yaw_player2
    Player[player_color].lookAt({
        position = { 0, 0, 0 },
        pitch = Config.CAMERA.pitch,
        yaw = yaw,
        distance = Config.CAMERA.distance,
    })
end

-- ============================================================
-- Seeker selection UI
-- ============================================================

---The seeker menu's art as custom UI assets: `{ name, url }` rows in a fixed order (portraits, badges, the
---custom-deck tile).
---@return table[]
function Setup.faction_assets()
    local out = {}
    for _, key in ipairs(ART_KEYS) do
        out[#out + 1] = { name = "engineSeekerPortrait_" .. key, url = STEAM_UGC .. PORTRAIT_ART[key] }
    end
    for _, key in ipairs(ART_KEYS) do
        out[#out + 1] = { name = "engineSeekerBadge_" .. key, url = STEAM_UGC .. BADGE_ART[key] }
    end
    out[#out + 1] = { name = "engineSeekerTile_custom", url = STEAM_UGC .. CUSTOM_DECK_ART }
    for _, key in ipairs(MENU_ART_KEYS) do
        out[#out + 1] = { name = "engineMenu_" .. key, url = STEAM_UGC .. MENU_ART[key] }
    end
    out[#out + 1] = { name = "engineSeekerPanelArt", url = STEAM_UGC .. PANEL_ART }
    -- (S417) the Workshop's shine, once its address is filled in
    local shine = Setup.SHINE_URL
    if type(shine) == "string" and shine ~= "" then
        out[#out + 1] = { name = "engineShine", url = shine:find("://", 1, true) and shine or (STEAM_UGC .. shine) }
    end
    -- (S387) the matchup pictures that exist, in the portraits' order
    for _, key in ipairs(ART_KEYS) do
        local vs = VS_ART[key]
        for _, side in ipairs({ "red", "blue" }) do
            if type(vs) == "table" and type(vs[side]) == "string" and vs[side] ~= "" then
                out[#out + 1] = { name = "engineSeekerVs_" .. key .. "_" .. side, url = STEAM_UGC .. vs[side] }
            end
        end
    end
    return out
end

---Make sure the save's custom UI assets hold the seeker menu's art. Every asset already there is kept (the mod's
---own Splash, Logo and banners); ours are appended, or corrected in place when the address differs. Writes
---only when something changed, because UI.setCustomAssets reloads the whole UI.
---@return boolean changed
function Setup.ensure_faction_assets()
    if not (UI and UI.getCustomAssets and UI.setCustomAssets) then
        return false
    end
    local list = {}
    local at = {}
    for i, a in ipairs(UI.getCustomAssets() or {}) do
        list[i] = { name = a.name, url = a.url, type = a.type }
        at[tostring(a.name)] = i
    end
    local changed = false
    for _, a in ipairs(Setup.faction_assets()) do
        local i = at[a.name]
        if not i then
            list[#list + 1] = a
            changed = true
        elseif list[i].url ~= a.url then
            list[i].url = a.url
            changed = true
        end
    end
    if changed then
        UI.setCustomAssets(list)
    end
    return changed
end

---Seconds after the seeker menu opens at which its art is asked for again.
Setup.SEEKER_ART_RETRY_AT = { 4, 10, 20, 35 }

local seeker_art_token = 0

---Hand TTS its own list of custom UI assets again. An image whose download
---failed (measured on a cold start, 2026-12-11: 13 of the 25 tiles blank after
---"Unable to complete SSL connection") is fetched again, and one that has
---arrived since is drawn. Picks already made stay (checked live).
---@return boolean written
function Setup.refresh_seeker_art()
    if not (UI and UI.getCustomAssets and UI.setCustomAssets) then
        return false
    end
    local list = {}
    for i, a in ipairs(UI.getCustomAssets() or {}) do
        list[i] = { name = a.name, url = a.url, type = a.type }
    end
    if #list == 0 then
        return false
    end
    UI.setCustomAssets(list)
    return true
end

---Ask for the art again a few times while the seeker menu is open. A new call
---or `Setup.stop_seeker_art_retries` cancels the ones still waiting.
function Setup.schedule_seeker_art_retries()
    seeker_art_token = seeker_art_token + 1
    local token = seeker_art_token
    if not (Wait and Wait.time) then
        return
    end
    for _, seconds in ipairs(Setup.SEEKER_ART_RETRY_AT) do
        Wait.time(function()
            if token == seeker_art_token then
                Setup.refresh_seeker_art()
            end
        end, seconds)
    end
end

---The seeker menu closed: no more art retries (a write reloads the whole UI).
function Setup.stop_seeker_art_retries()
    seeker_art_token = seeker_art_token + 1
end

---What a seat's name line shows for a key: the name, its colour and the badge beside it (nil = no badge).
---@param key string|nil a seeker key, "none" (the Deck Importer), or nil (nothing picked)
---@return string text, string color, string|nil badge
local function name_line(key)
    if key == "none" then
        return CUSTOM_DECK_NAME, "#DDDDDD", "engineSeekerTile_custom"
    end
    local seeker = key and SEEKER_BY_KEY[key]
    if not seeker then
        return NAME_HINT, NAME_HINT_COLOR, nil
    end
    return seeker.name, FACTION_DISPLAY[seeker.faction].color, "engineSeekerBadge_" .. key
end

---Write a seat's name line.
---@param side string "red" or "blue"
---@param key string|nil
local function show_name(side, key)
    local id = (side == "red") and "seekerRedName" or "seekerBlueName"
    local text, color, badge = name_line(key)
    UI.setAttribute(id, "text", text)
    UI.setAttribute(id, "color", color)
    if badge then
        UI.setAttribute(id .. "Badge", "image", badge)
    end
    UI.setAttribute(id .. "Badge", "color", badge and "#FFFFFFFF" or "#FFFFFF00")
end

---One seat's part of the panel: its name line, then its row of portrait tiles (the twelve Seekers in menu
---order; S351: no custom-deck tile).
---@param xml string[]
---@param side string "red" or "blue"
local function seat_rows(xml, side)
    local cap = (side == "red") and "Red" or "Blue"
    table.insert(
        xml,
        '    <HorizontalLayout spacing="8" preferredHeight="40" childForceExpandWidth="false"'
            .. ' childForceExpandHeight="false" childAlignment="MiddleLeft">'
    )
    table.insert(
        xml,
        string.format(
            '      <Text text="%s" color="%s" fontSize="20" fontStyle="Bold" alignment="MiddleLeft"'
                .. ' preferredWidth="64" preferredHeight="36" />',
            cap:upper(),
            (side == "red") and "#FF6B6B" or "#6BA3FF"
        )
    )
    table.insert(
        xml,
        string.format(
            '      <Image id="seeker%sNameBadge" image="engineSeekerTile_custom" preserveAspect="true"'
                .. ' color="#FFFFFF00" preferredWidth="34" preferredHeight="34" />',
            cap
        )
    )
    table.insert(
        xml,
        string.format(
            '      <Text id="seeker%sName" text="%s" color="%s" fontSize="24" fontStyle="Bold"'
                .. ' shadow="#000000" shadowDistance="2 -2" alignment="MiddleLeft"'
                .. ' preferredWidth="900" preferredHeight="36" />',
            cap,
            NAME_HINT,
            NAME_HINT_COLOR
        )
    )
    table.insert(xml, "    </HorizontalLayout>")
    table.insert(
        xml,
        string.format(
            '    <HorizontalLayout spacing="%d" preferredHeight="%d" childForceExpandWidth="false"'
                .. ' childForceExpandHeight="false" childAlignment="MiddleCenter">',
            TILE_GAP,
            TILE_SIZE
        )
    )
    local inner = TILE_SIZE - 2 * TILE_FRAME
    local function tile(key, image, badge)
        table.insert(
            xml,
            string.format(
                '      <Panel id="seeker%sTile_%s" preferredWidth="%d" preferredHeight="%d" color="%s">',
                cap,
                key,
                TILE_SIZE,
                TILE_SIZE,
                FRAME_IDLE
            )
        )
        table.insert(
            xml,
            string.format(
                '        <Button id="seeker%s_%s" onClick="onSeeker%s_%s" onMouseEnter="onSeekerHover"'
                    .. ' onMouseExit="onSeekerHoverEnd" image="%s" colors="%s" width="%d" height="%d" />',
                cap,
                key,
                cap,
                key,
                image,
                TINT_IDLE,
                inner,
                inner
            )
        )
        if badge then
            table.insert(
                xml,
                string.format(
                    '        <Image image="%s" preserveAspect="true" raycastTarget="false"'
                        .. ' rectAlignment="LowerRight" width="%d" height="%d" />',
                    badge,
                    TILE_BADGE,
                    TILE_BADGE
                )
            )
        end
        table.insert(xml, "      </Panel>")
    end
    for _, seeker in ipairs(SEEKER_LIST) do
        tile(seeker.key, "engineSeekerPortrait_" .. seeker.key, "engineSeekerBadge_" .. seeker.key)
    end
    -- S351 (the Decks screen): no custom-deck tile any more. A custom deck is imported in the seat's half of the
    -- Decks screen (lua/decks_ui.lua); the onSeekerRed_none / onSeekerBlue_none globals stay for old drivers.
    table.insert(xml, "    </HorizontalLayout>")
end

local POP_SPACER = 66
-- the width of a card wing (the card 270, its frame 4 + 4, a margin of 12 each side); see CARD_W below
local CARD_WING = 302

---One seat's pop-out, hidden until the pointer is on a tile of its row.
---@param xml string[]
---@param cap string "Red" or "Blue"
local function pop_out(xml, cap)
    local w = POP_ART + 2 * POP_FRAME
    local h = POP_ART + POP_PLATE + 2 * POP_FRAME
    table.insert(
        xml,
        string.format(
            '  <Panel id="seeker%sPop" active="false" ignoreLayout="true" raycastTarget="false"'
                .. ' rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d" color="#FFFFFF">',
            cap,
            w,
            h
        )
    )
    table.insert(
        xml,
        string.format(
            '    <Image id="seeker%sPopArt" image="engineSeekerTile_custom" raycastTarget="false"'
                .. ' rectAlignment="UpperCenter" offsetXY="0 -%d" width="%d" height="%d" />',
            cap,
            POP_FRAME,
            POP_ART,
            POP_ART
        )
    )
    table.insert(
        xml,
        string.format(
            '    <Image id="seeker%sPopBadge" image="engineSeekerTile_custom" raycastTarget="false"'
                .. ' rectAlignment="UpperRight" offsetXY="-%d -%d" width="44" height="44" />',
            cap,
            POP_FRAME,
            POP_FRAME + POP_ART - 44
        )
    )
    table.insert(
        xml,
        string.format(
            '    <Panel raycastTarget="false" rectAlignment="LowerCenter" offsetXY="0 %d" width="%d"'
                .. ' height="%d" color="#0a0a12">',
            POP_FRAME,
            POP_ART,
            POP_PLATE
        )
    )
    table.insert(
        xml,
        string.format(
            '      <Text id="seeker%sPopName" text="" color="#FFFFFF" fontStyle="Bold" raycastTarget="false"'
                .. ' fontSize="15"'
                .. ' alignment="MiddleCenter" />',
            cap
        )
    )
    table.insert(xml, "    </Panel>")
    table.insert(xml, "  </Panel>")
end

---Where a seat's pop-out sits for a tile: centred on the tile, kept inside the panel.
---@param side string "red" or "blue"
---@param index number the tile's place in its row, from 0
---@return string offsetXY from the panel's upper left corner
local function pop_offset(side, index)
    local tiles = #SEEKER_LIST
    local rows_w = tiles * TILE_SIZE + (tiles - 1) * TILE_GAP + 2 * PANEL_PAD
    local w = POP_ART + 2 * POP_FRAME
    -- CARD_WING: the rows start after the left card wing
    local x = PANEL_PAD + index * (TILE_SIZE + TILE_GAP) + TILE_SIZE / 2 - w / 2
    x = CARD_WING + math.max(4, math.min(rows_w - w - 4, x))
    -- the rows: title 34, then per seat a name line of 40 and the tiles, spacing 6
    local row_y = PANEL_PAD + 34 + 6 + 40 + 6 + ((side == "blue") and (TILE_SIZE + 6 + 40 + 6) or 0)
    local y = row_y + TILE_SIZE / 2 - POP_ART / 2 - POP_FRAME
    return string.format("%d -%d", math.floor(x + 0.5), math.floor(y + 0.5))
end

-- The picked Seeker's own card in the panel (owner's idea, 2026-12-15): Red's on the left, Blue's on the
-- right. The face is cut out of the deck's image sheet with a <Mask>: the sheet is drawn at its full size
-- (columns x rows cards) behind a card-sized window and moved so the Seeker's cell shows. The image is given by
-- its address, not as a custom UI asset, so only a picked Seeker's sheet is loaded (measured live 2026-12-16:
-- an address works in the XML and through setAttribute). Registering twelve sheets as assets would load them
-- all at every start.
-- The cards are part of the panel (owner's choice of 2026-12-16, design "A2, duel frame"): a wing on each side
-- holds the seat's card in a gold frame, the seat's colour fades in from that edge, and a VS medal sits between
-- the two rows. The card is large enough to read, which is why the portraits went from 84 to 76: wider than
-- about 1700 the panel would not fit a 16:10 screen.
local CARD_W = 270
local CARD_H = 378
local CARD_FRAME = 4
local WING_PAD = 12
local WING = CARD_WING
-- solid: through a see-through panel the table's edges showed as stray lines (owner, 2026-12-16)
local PANEL_BG = "#141012FF"
-- The main menu's colours (ui.lua, engineLanding), so the two screens match (owner, 2026-12-16: the gold frames
-- did not): its panel colour, its frame colour for every frame here, its muted text colour for the VS mark.
local FRAME = "#5B4F52"
local MUTED = "#A09890"
-- the plate behind the rows is half see-through, so the background's flow shows behind them
local PLATE = "#1C171980"

---The width of the two portrait rows with their padding (the panel without its wings).
---@return number
local function rows_width()
    local tiles = #SEEKER_LIST
    return tiles * TILE_SIZE + (tiles - 1) * TILE_GAP + 2 * PANEL_PAD
end

---One seat's card slot in its wing, with no frame (owner, 2026-12-16): the masked card, on the centre of the
---background's vortex, or while nothing is picked the seat's name under that vortex.
---@param xml string[]
---@param cap string "Red" or "Blue"
local function card_slot(xml, cap)
    local side = (cap == "Red") and "red" or "blue"
    table.insert(
        xml,
        string.format(
            '  <Panel id="seeker%sCard" ignoreLayout="true" onMouseEnter="onSeekerCardHover"'
                .. ' onMouseExit="onSeekerCardHoverEnd" rectAlignment="%s" offsetXY="%d 0" width="%d"'
                .. ' height="%d" color="#00000000">',
            cap,
            (side == "red") and "MiddleLeft" or "MiddleRight",
            (side == "red") and WING_PAD or -WING_PAD,
            CARD_W + 2 * CARD_FRAME,
            CARD_H + 2 * CARD_FRAME
        )
    )
    table.insert(
        xml,
        string.format(
            '    <Text id="seeker%sCardHint" raycastTarget="false" rectAlignment="LowerCenter" offsetXY="0 14"'
                .. ' height="56" text="%s&#xA;&lt;size=15&gt;pick a Seeker&lt;/size&gt;"'
                .. ' color="%s" fontSize="24" fontStyle="Bold" alignment="MiddleCenter" />',
            cap,
            cap:upper(),
            (side == "red") and "#FF6B6B" or "#6BA3FF"
        )
    )
    table.insert(
        xml,
        string.format(
            '    <Mask id="seeker%sCardMask" active="false" raycastTarget="false" rectAlignment="MiddleCenter"'
                .. ' width="%d" height="%d" color="#FFFFFF" showMaskGraphic="false">',
            cap,
            CARD_W,
            CARD_H
        )
    )
    table.insert(
        xml,
        string.format(
            '      <Image id="seeker%sCardImg" image="engineSeekerTile_custom" raycastTarget="false"'
                .. ' rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d" />',
            cap,
            CARD_W,
            CARD_H
        )
    )
    table.insert(xml, "    </Mask>")
    table.insert(xml, "  </Panel>")
end

-- The card under the pointer, enlarged over its own slot (owner, 2026-12-16: Nar'Tak's text was hard to read at
-- the slot's size; "on top of the panel, not next to it"). It starts at the slot's outer edge and grows inwards,
-- past the panel's top and bottom edges. Nothing in it takes the pointer, so the slot under it keeps its hover.
local BIG_W = 430
local BIG_H = 602

---One seat's enlarged card, hidden until the pointer is on the seat's card slot.
---@param xml string[]
---@param cap string "Red" or "Blue"
local function card_big(xml, cap)
    local side = (cap == "Red") and "red" or "blue"
    table.insert(
        xml,
        string.format(
            '  <Panel id="seeker%sCardBig" ignoreLayout="true" active="false" raycastTarget="false"'
                .. ' rectAlignment="%s" offsetXY="%d 0" width="%d" height="%d" color="#00000000">',
            cap,
            (side == "red") and "MiddleLeft" or "MiddleRight",
            (side == "red") and WING_PAD or -WING_PAD,
            BIG_W + 2 * CARD_FRAME,
            BIG_H + 2 * CARD_FRAME
        )
    )
    table.insert(
        xml,
        string.format(
            '    <Mask raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="#FFFFFF"'
                .. ' showMaskGraphic="false">',
            BIG_W,
            BIG_H
        )
    )
    table.insert(
        xml,
        string.format(
            '      <Image id="seeker%sCardBigImg" image="engineSeekerTile_custom" raycastTarget="false"'
                .. ' rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d" />',
            cap,
            BIG_W,
            BIG_H
        )
    )
    table.insert(xml, "    </Mask>")
    table.insert(xml, "  </Panel>")
end

-- the card face each seat's slot shows now (nil = the seat's name)
local seeker_card_shown = {}

-- a Seeker's card face, by key: { url, cols, rows, cell }. Only a found face is kept: a box that is not on the
-- table yet is looked for again at the next pick.
local seeker_card_faces = {}

---Forget the card faces found so far (specs).
function Setup._forget_seeker_card_faces()
    seeker_card_faces = {}
end

---Where a Seeker's own card is on its deck's image sheet, read from the deck box on the table: the card whose
---CARD_DB type is "seeker", its sheet's address and grid, and its cell (CardID mod 100). nil when the box, the
---deck or the card is not there. Never throws.
---@param key string
---@return table|nil { url, cols, rows, cell }
function Setup.seeker_card_face(key)
    local seeker = key and SEEKER_BY_KEY[key]
    if not seeker then
        return nil
    end
    if seeker_card_faces[key] then
        return seeker_card_faces[key]
    end
    local face = nil
    pcall(function()
        local box = getObjectFromGUID(seeker.guid)
        local data = box and box.getData()
        for _, child in ipairs((data and data.ContainedObjects) or {}) do
            if child.Name == "Deck" and face == nil then
                for _, card in ipairs(child.ContainedObjects or {}) do
                    local name = CARD_ID_MAP and CARD_ID_MAP[card.CardID]
                    local db = name and CARD_DB and CARD_DB[name]
                    if db and db.card_type == "seeker" then
                        local sheet_id = math.floor(card.CardID / 100)
                        local sheets = card.CustomDeck or child.CustomDeck or {}
                        local sheet = sheets[sheet_id] or sheets[tostring(sheet_id)]
                        if not sheet and child.CustomDeck then
                            sheet = child.CustomDeck[sheet_id] or child.CustomDeck[tostring(sheet_id)]
                        end
                        local cols = sheet and tonumber(sheet.NumWidth) or 0
                        local rows = sheet and tonumber(sheet.NumHeight) or 0
                        if
                            sheet
                            and type(sheet.FaceURL) == "string"
                            and sheet.FaceURL ~= ""
                            and cols > 0
                            and rows > 0
                        then
                            face = { url = sheet.FaceURL, cols = cols, rows = rows, cell = card.CardID % 100 }
                        end
                        break
                    end
                end
            end
        end
    end)
    seeker_card_faces[key] = face
    return face
end

---Show a seat's picked Seeker card in its wing, or the seat's name there instead (nothing picked, the
---custom-deck tile, or a Seeker whose card could not be found).
---@param side string "red" or "blue"
---@param key string|nil
function Setup.show_seeker_card(side, key)
    local cap = (side == "red") and "Red" or "Blue"
    local face = (key and key ~= "none") and Setup.seeker_card_face(key) or nil
    seeker_card_shown[side] = face
    UI.setAttribute("seeker" .. cap .. "CardBig", "active", "false")
    if not face then
        UI.setAttribute("seeker" .. cap .. "CardMask", "active", "false")
        UI.setAttribute(
            "seeker" .. cap .. "CardHint",
            "text",
            cap:upper() .. "\n<size=15>" .. ((key == "none") and "custom deck" or "pick a Seeker") .. "</size>"
        )
        UI.setAttribute("seeker" .. cap .. "CardHint", "active", "true")
        return
    end
    local col = face.cell % face.cols
    local row = math.floor(face.cell / face.cols)
    local img = "seeker" .. cap .. "CardImg"
    UI.setAttribute(img, "image", face.url)
    UI.setAttribute(img, "width", tostring(face.cols * CARD_W))
    UI.setAttribute(img, "height", tostring(face.rows * CARD_H))
    -- from the window's upper left corner: left by the columns before the cell, up by the rows above it
    UI.setAttribute(img, "offsetXY", string.format("%d %d", -col * CARD_W, row * CARD_H))
    UI.setAttribute("seeker" .. cap .. "CardHint", "active", "false")
    UI.setAttribute("seeker" .. cap .. "CardMask", "active", "true")
end

---The pointer entered or left a seat's card slot: the card is shown enlarged over the slot, or hidden. A slot
---with no card shows nothing.
---@param id string "seekerRedCard" or "seekerBlueCard"
---@param entered boolean
function Setup.hover_seeker_card(id, entered)
    local cap = tostring(id):match("^seeker(%a+)Card$")
    if cap ~= "Red" and cap ~= "Blue" then
        return
    end
    local face = seeker_card_shown[(cap == "Red") and "red" or "blue"]
    local big = "seeker" .. cap .. "CardBig"
    if not (entered and face) then
        UI.setAttribute(big, "active", "false")
        return
    end
    local col = face.cell % face.cols
    local row = math.floor(face.cell / face.cols)
    UI.setAttribute(big .. "Img", "image", face.url)
    UI.setAttribute(big .. "Img", "width", tostring(face.cols * BIG_W))
    UI.setAttribute(big .. "Img", "height", tostring(face.rows * BIG_H))
    UI.setAttribute(big .. "Img", "offsetXY", string.format("%d %d", -col * BIG_W, row * BIG_H))
    UI.setAttribute(big, "active", "true")
end

---Build the seeker selection panel XML (S231, owner's design of 2026-12-10): one row of large portraits per
---seat. A click on a portrait picks that Seeker for the seat; the seat's name line shows the pick. The portrait
---under the pointer pops out, larger, with its name on a plate.
function Setup.init_ui()
    local rows_w = rows_width()
    local width = rows_w + 2 * WING
    -- title 34, two seats of 40 + TILE_SIZE, a spacer (room for the Blue row's pop-out) and START GAME 40,
    -- spacing 6, padding 16 + 16
    local height = 34 + 2 * (40 + TILE_SIZE) + POP_SPACER + 40 + 6 * 6 + 2 * PANEL_PAD
    local xml = {
        '<Panel id="seekerPanel"',
        string.format('    height="%d" width="%d"', height, width),
        '    rectAlignment="MiddleCenter" offsetXY="0 30"',
        -- no outline attribute here: a gold outline tints the whole panel olive (seen live 2026-12-16), and the
        -- panel has no frame at all (owner, 2026-12-16)
        string.format('    color="%s"', PANEL_BG),
        string.format(
            '    padding="%d %d %d %d" active="false"',
            WING + PANEL_PAD,
            WING + PANEL_PAD,
            PANEL_PAD,
            PANEL_PAD
        ),
        '    allowDragging="true"',
        '    returnToOriginalPositionWhenReleased="false">',
    }
    -- Every child with its own offset carries ignoreLayout: a Panel with padding lays its children out, and
    -- without it they were stretched over the rows (seen live 2026-12-16).
    -- behind the rows: the background image, a plate under the two rows, a thin rule each side of the title
    table.insert(
        xml,
        string.format(
            '  <Image ignoreLayout="true" raycastTarget="false" image="engineSeekerPanelArt"'
                .. ' rectAlignment="MiddleCenter" width="%d" height="%d" />',
            width,
            height
        )
    )
    table.insert(
        xml,
        string.format(
            '  <Panel ignoreLayout="true"'
                .. ' raycastTarget="false" rectAlignment="UpperCenter" offsetXY="0 -%d" width="%d" height="%d"'
                .. ' color="%s" />',
            PANEL_PAD + 34 + 6 - 4,
            rows_w - 2 * PANEL_PAD + 16,
            -- two seats of a name line 40 and the tiles, three gaps of 6 between those four, 4 above and below.
            -- No outline: its left edge read as a stray line beside Red's card (owner, 2026-12-16).
            2 * (40 + TILE_SIZE) + 3 * 6 + 8,
            PLATE
        )
    )
    for _, align in ipairs({ "UpperLeft", "UpperRight" }) do
        table.insert(
            xml,
            string.format(
                '  <Panel ignoreLayout="true"'
                    .. ' raycastTarget="false" rectAlignment="%s" offsetXY="%d -%d" width="%d" height="1"'
                    .. ' color="#5B4F52" />',
                align,
                (align == "UpperLeft") and (WING + PANEL_PAD) or -(WING + PANEL_PAD),
                PANEL_PAD + 17,
                math.floor(rows_w / 2 - PANEL_PAD - 170)
            )
        )
    end
    local rows = {
        '  <VerticalLayout spacing="6" childForceExpandHeight="false">',
        '    <Text text="SELECT YOUR SEEKERS"',
        '        color="#FFD700" fontSize="24" fontStyle="Bold"',
        '        alignment="MiddleCenter" preferredHeight="34" />',
    }
    for _, line in ipairs(rows) do
        table.insert(xml, line)
    end
    seat_rows(xml, "red")
    seat_rows(xml, "blue")
    table.insert(xml, string.format('    <Text text="" preferredHeight="%d" />', POP_SPACER))
    table.insert(
        xml,
        '    <Button id="seekerConfirm"'
            .. ' onClick="onConfirmSeekers"'
            -- (S382: "NEXT: DECKS" when confirming opens the Decks screen; Setup.paint_seeker_confirm keeps it so)
            .. ' text="'
            .. Setup.seeker_confirm_label()
            .. '" textColor="#FFFFFF"'
            .. ' fontSize="18" fontStyle="Bold"'
            .. ' colors="#2d5a27|#3d7a37|#1d4a17|#2d5a2788"'
            .. ' preferredHeight="40" />'
    )
    table.insert(xml, "  </VerticalLayout>")
    -- after the rows, so they draw over every tile; nothing in them takes the pointer (the tile under a
    -- pop-out must keep its hover)
    -- the VS mark on the line between the two rows (Blue's name line), in the middle of the panel: small muted
    -- letters between two short rules, no box (owner, 2026-12-16: the gold medal was too much)
    table.insert(
        xml,
        string.format(
            '  <Panel ignoreLayout="true" raycastTarget="false" rectAlignment="UpperCenter" offsetXY="0 -%d"'
                .. ' width="150" height="36" color="#00000000">',
            PANEL_PAD + 34 + 6 + 40 + 6 + TILE_SIZE + 6 + 2
        )
    )
    for _, align in ipairs({ "MiddleLeft", "MiddleRight" }) do
        table.insert(
            xml,
            string.format(
                '    <Panel raycastTarget="false" rectAlignment="%s" width="48" height="1" color="%s" />',
                align,
                FRAME
            )
        )
    end
    table.insert(
        xml,
        string.format(
            '    <Text raycastTarget="false" text="VS" color="%s" fontSize="15" alignment="MiddleCenter" />',
            MUTED
        )
    )
    table.insert(xml, "  </Panel>")
    pop_out(xml, "Red")
    pop_out(xml, "Blue")
    card_slot(xml, "Red")
    card_slot(xml, "Blue")
    card_big(xml, "Red")
    card_big(xml, "Blue")
    table.insert(xml, "</Panel>")
    return table.concat(xml, "\n")
end

-- the tile under the pointer, per seat row (nil = none)
local seeker_hover = {}

---Handle seeker selection for a player.
---@param player_side string "red" or "blue"
---@param key string Seeker key or "none"
function Setup.select_seeker(player_side, key)
    local cap = player_side == "red" and "Red" or "Blue"

    -- Deselect previous
    local prev = seeker_selection[player_side]
    if prev then
        UI.setAttribute("seeker" .. cap .. "Tile_" .. prev, "color", FRAME_IDLE)
        UI.setAttribute("seeker" .. cap .. "_" .. prev, "colors", TINT_IDLE)
    end

    -- Select new
    seeker_selection[player_side] = key
    UI.setAttribute("seeker" .. cap .. "Tile_" .. key, "color", FRAME_SIDE[player_side])
    UI.setAttribute("seeker" .. cap .. "_" .. key, "colors", TINT_PICKED)
    show_name(player_side, key)
    Setup.show_seeker_card(player_side, key)
    Setup.paint_seeker_confirm()
end

---The pointer entered or left a portrait: the seat's pop-out shows that portrait, larger, over its tile, with
---the name on a plate; on leaving it hides.
---@param id string the portrait's id, "seekerRed_<key>" or "seekerBlue_<key>"
---@param entered boolean
function Setup.hover_seeker(id, entered)
    local cap, key = tostring(id):match("^seeker(%a+)_(%w+)$")
    -- (the old custom-deck tile, "none", is no longer on the panel: S351 moved Custom into the Decks screen)
    if not key or (cap ~= "Red" and cap ~= "Blue") or not SEEKER_BY_KEY[key] then
        return
    end
    local side = (cap == "Red") and "red" or "blue"
    local pop = "seeker" .. cap .. "Pop"
    if entered then
        local index = #SEEKER_LIST
        for i, seeker in ipairs(SEEKER_LIST) do
            if seeker.key == key then
                index = i - 1
            end
        end
        local text, color, badge = name_line(key)
        seeker_hover[side] = key
        UI.setAttribute(pop .. "Art", "image", "engineSeekerPortrait_" .. key)
        UI.setAttribute(pop .. "Badge", "image", badge)
        UI.setAttribute(pop .. "Badge", "color", "#FFFFFFFF")
        -- "Londriel, Spellwarden": the name, then the epithet smaller on a second line
        local first, epithet = text:match("^(.-), (.+)$")
        if first then
            text = first .. "\n<size=11>" .. epithet .. "</size>"
        end
        UI.setAttribute(pop .. "Name", "text", text)
        UI.setAttribute(pop .. "Name", "color", color)
        UI.setAttribute(pop, "offsetXY", pop_offset(side, index))
        UI.setAttribute(pop, "active", "true")
    elseif seeker_hover[side] == key then
        -- a late "left" for a tile the pointer has already moved on from changes nothing
        seeker_hover[side] = nil
        UI.setAttribute(pop, "active", "false")
    end
end

---Take a seat's pick back: nothing picked, as when the menu opens.
---@param player_side string "red" | "blue"
function Setup.clear_seeker(player_side)
    local cap = player_side == "red" and "Red" or "Blue"
    local prev = seeker_selection[player_side]
    if prev then
        UI.setAttribute("seeker" .. cap .. "Tile_" .. prev, "color", FRAME_IDLE)
        UI.setAttribute("seeker" .. cap .. "_" .. prev, "colors", TINT_IDLE)
    end
    seeker_selection[player_side] = nil
    show_name(player_side, nil)
    Setup.show_seeker_card(player_side, nil)
    Setup.paint_seeker_confirm()
end

---S81 (BOT-c): give every BOT seat with nothing picked a random seeker other
---than the opposite seat's, and name it in one chat line. A human may still
---pick for the bot on the panel, and that pick is kept: a seeker, or the
---custom-deck tile ("none"), which gives the bot an imported deck (player
---report, 2026-12-11: the bot's custom-deck pick was replaced by a random
---seeker). Runs at the top of `Setup.confirm_seeker_selection`, before its
---"select at least one" refusal, so a bot-vs-bot soak needs no clicks here.
---@return table<string, string> side -> key, for each seat it picked
function Setup._auto_pick_bot_seekers()
    local picked = {}
    for _, side in ipairs({ "red", "blue" }) do
        local pk = (side == "red") and "player1" or "player2"
        local cur = seeker_selection[side]
        if State.is_bot and State.is_bot(pk) and cur == nil then
            local other = seeker_selection[(side == "red") and "blue" or "red"]
            local pool = {}
            for _, s in ipairs(SEEKER_LIST) do
                if s.key ~= other then
                    table.insert(pool, s)
                end
            end
            local choice = pool[math.random(1, #pool)]
            Setup.select_seeker(side, choice.key)
            picked[side] = choice.key
            local colour = (State.players[pk] and State.players[pk].color) or ((side == "red") and "Red" or "Blue")
            printToAll("[Bot] " .. colour .. " (Bot) plays " .. choice.name .. ".", { r = 0.6, g = 0.85, b = 1 })
        end
    end
    return picked
end

---The current seeker selection, per side (read-only copy; a spec and a probe
---read it).
---@return table { red = key|nil, blue = key|nil }
function Setup.get_seeker_selection()
    return { red = seeker_selection.red, blue = seeker_selection.blue }
end

---S351: a Seeker's menu name by key ("liena" -> "Liena, Who Dreams"), nil for an unknown key.
---@param key string|nil
---@return string|nil
function Setup.seeker_name(key)
    local s = key and SEEKER_BY_KEY[key]
    return s and s.name or nil
end

---R-UI-3: the Seeker keys in the seeker menu's order (SEEKER_LIST), a fresh array each call (the Deck Analyser's
---Seeker row reads it: lua/analyser_ui.lua A.SEEKERS).
---@return string[]
function Setup.seeker_keys()
    local out = {}
    for i, s in ipairs(SEEKER_LIST) do
        out[i] = s.key
    end
    return out
end

---Resolve a card name from its CardID via CARD_ID_MAP, falling back to the
---nickname. Routed through Config.map_card_id so importer-spawned cards
---(carde.io face URL, TTS-assigned CardID that may collide with the map)
---resolve by nickname, never by the colliding ID.
---@param card_id number|nil
---@param nickname string|nil
---@param custom_deck table|nil CustomDeck table from the card's data
---@return string
local function resolve_card_name(card_id, nickname, custom_deck)
    local name = Config.map_card_id(card_id, custom_deck)
    if name and name ~= "" then
        return name
    end
    return nickname or ""
end

-- S51 F7: where each seat's Deck Importer drops its sideboard. Red's importer
-- (mod_extracts/new_importer_script.lua:90) uses (17, 0.77, -17); Blue's
-- (mod_extracts/deck_spawner_script.lua:93) uses (-17, 0.77, 17) -- a mirror
-- through the origin, like the standee trays. Only the Clash / standard spot:
-- the allegiance/nemesis layouts (x = 32.5) are not engine-supported modes.
-- A loose Card within SIDEBOARD_RADIUS of its seat's spot is a one-card
-- sideboard and is skipped by populate_decks_from_table. 1.5 is well short of
-- the nearest drawable slot (the deck at z = -13, 4 away).
local SIDEBOARD_SPOT = {
    player1 = { x = 17, z = -17 },
    player2 = { x = -17, z = 17 },
}
local SIDEBOARD_RADIUS = 1.5

---Determine which player's logical deck a table position belongs to.
---@param z number
---@return string|nil "player1", "player2", or nil if outside both zones
local function zone_of(z)
    if z < -5 then
        return "player1"
    end
    if z > 5 then
        return "player2"
    end
    return nil
end

---Record a legacy/seeker card found sitting loose on its asset slot while
---scanning a player's table zone (the Card branch of populate_decks_from_table
---only -- a card found INSIDE a Deck object is a different case, see the
---Deck branch's own handling below, and must NOT reach this function: it is
---still physically inside the deck, so recording/registering it here would
---make the logical deck disagree with the physical one).
---This is the sibling path to Setup.unpack_deck_box's classify_seeker_deck_card
---extraction: unpack_deck_box only runs for players who used a shipped seeker
---deck box, but Setup.populate_decks_from_table runs for EVERY player
---(commit_start_game always calls it), so it must independently recognize
---legacy/seeker cards left on the table by an imported-deck player and
---record + (for legacy) register them exactly like unpack_deck_box does.
---
---Guarded so it never clobbers a value unpack_deck_box already set: deck-box
---players run this same scan (commit_start_game is unconditional), and their
---legacy_card / seeker_card are already correct by the time this runs. Only
---assigns when the field is currently nil; a different non-nil name found on
---the table is a real mismatch (table doesn't match the deck box) and gets a
---warning instead of silently overwriting the working registration.
---@param player_key string
---@param name string Resolved card name
---@param card_type string "legacy" or "seeker" (CARD_DB card_type)
---@param guid string|nil GUID of the physical card, for Bridge._card_owners tagging (seeker only)
local function _record_asset_card(player_key, name, card_type, guid)
    local player = State.players[player_key]
    local field = card_type == "legacy" and "legacy_card" or "seeker_card"
    local existing = player[field]
    if existing then
        if existing ~= name then
            printToAll(
                string.format(
                    "[Setup] WARNING: found %s card '%s' on %s's table, but '%s' is already "
                        .. "registered. Keeping '%s' -- check that the table matches the deck box.",
                    card_type,
                    name,
                    player_key,
                    existing,
                    existing
                ),
                { 1, 0.6, 0.2 }
            )
        end
        return
    end
    player[field] = name

    -- Tag the physical card's GUID to this player, mirroring
    -- unpack_deck_box's identical tagging (~setup.lua:1135). Without it, two
    -- seats independently importing decks with the SAME seeker leave both
    -- cards untagged, so Bridge.detect_zone_card's guid_owner lookup misses
    -- for both and it falls back to x-distance guessing against
    -- SEEKER_ZONE_POSITIONS -- which mis-attributes a dragged card when it's
    -- no longer sitting at its home slot.
    if card_type == "seeker" and Bridge and guid and guid ~= "" then
        Bridge._card_owners = Bridge._card_owners or {}
        Bridge._card_owners[guid] = player_key
    end

    if card_type ~= "legacy" then
        return
    end

    -- Register the legacy's global effect NOW, mirroring unpack_deck_box
    -- (~setup.lua:1056). pcall-wrapped for the same reason: this scan sits on
    -- commit_start_game's path to Phases.start_game(), and a throw here must
    -- not abort game start.
    if EffectRegistry and EffectRegistry.register_legacy then
        local ok, err = pcall(function()
            EffectRegistry.register_legacy(player_key, name)
        end)
        if not ok then
            printToAll(
                "[Setup] register_legacy failed for " .. tostring(name) .. ": " .. tostring(err),
                { 1, 0.3, 0.3 }
            )
        end
    end

    -- Starting echo, mirroring unpack_deck_box's db.echo_cost assignment.
    -- Only reached when this call just newly assigned legacy_card (the
    -- existing-check above returns early otherwise), so a deck-box player
    -- whose echo unpack_deck_box already set never gets it re-applied here.
    local db = CARD_DB and CARD_DB[name]
    if db and db.echo_cost then
        player.echo = db.echo_cost
        -- Guarded like register_legacy above: this is the same scan on
        -- commit_start_game's synchronous path to Phases.start_game(), so a
        -- throw from UI_Engine.update() must not abort the rest of the scan
        -- (and therefore game start) either.
        if UI_Engine and UI_Engine.update then
            local ok, err = pcall(UI_Engine.update)
            if not ok then
                printToAll(
                    "[Setup] UI_Engine.update failed after recording " .. tostring(name) .. ": " .. tostring(err),
                    { 1, 0.3, 0.3 }
                )
            end
        end
    end
end

---Warn about a legacy/seeker card found INSIDE a Deck object instead of on
---its asset slot. Unlike a loose Card sitting at the slot (_record_asset_card
---above), a card still inside a Deck object is left in State.players[pk].deck
---here on purpose: physically extracting it to its slot is what
---unpack_deck_box does, and doing that surgery on commit_start_game's
---critical path is a much larger change than this scan should make. A
---previous version excluded the card from the logical deck without removing
---it from the physical one, which made the logical (30) and physical (32)
---deck counts permanently disagree -- the Seeker stayed buried until
---randomly drawn and never reached its slot, and the Legacy was eventually
---drawn as a dead physical card `stage_unit` rejects, plus the desync made
---`Phases._draw_card` fire the empty-deck loss check two draws early. A
---loud, consistent warning is strictly better than that silent divergence.
---@param player_key string
---@param name string Resolved card name
---@param card_type string "legacy" or "seeker" (CARD_DB card_type)
local function _warn_deck_contained_asset_card(player_key, name, card_type)
    local consequence = card_type == "legacy" and "its effect will NOT be registered and will not work"
        or "it will stay buried in the deck instead of showing at the seeker zone"
    printToAll(
        string.format(
            "[Setup] WARNING: %s card '%s' found inside %s's imported deck instead of on its "
                .. "%s asset slot. Move it to that slot before starting the game -- otherwise %s.",
            card_type,
            name,
            player_key,
            card_type,
            consequence
        ),
        { 1, 0.6, 0.2 }
    )
end

---Boot the game from the post-seeker-confirm "Start the Game" prompt.
---Three-step pipeline: scan physical decks → spawn bid zones → start the
---phase machine (mulligan + setup bid → deploy). Skipping the populate
---step would leave State.players[*].deck empty and Phases.start_game
---would abort at its empty-deck guard. Used by the setup_ready decision
---callback in two places: confirm_seeker_selection and main.lua onLoad
---rehydration.
function Setup.commit_start_game()
    -- Guarded-terminal rule, ABORT variant. The scan walks getAllObjects()
    -- through bare TTS accessors (obj.getGUID / getPosition / getData) and a
    -- stale or destroyed object in that snapshot throws a CLR NRE. This
    -- function runs from the setup_ready decision callback, which
    -- State.resolve_decision pcalls (state.lua:628-634) -- but only AFTER it
    -- already nil'd State.pending_decision (state.lua:572). So an unguarded
    -- throw printed one red "[decision callback failed]" line and left the
    -- seat with nothing clickable: no bid zones, no mulligan, no retry. The
    -- game was bricked in setup until a full reload.
    --
    -- We abort rather than continue (the opposite of spawn_bid_zones below,
    -- and of the two pcalls inside the scan itself) because a partial scan is
    -- worse than no scan: State.players[pk].deck holds only the cards inserted
    -- before the throw while the physical deck still holds all of them, and
    -- the first Bridge.shuffle_deck resyncs logical from physical -- baking
    -- that divergence in permanently (Seeker buried, Legacy drawn as a dead
    -- card, empty-deck loss firing two draws early; see the doc block on
    -- _warn_deck_contained_asset_card). Phases.start_game's own empty-deck
    -- guard does not catch it, because a partial deck is not empty.
    --
    -- S351: the Decks screen's Start. First, so whichever answer started the game (the big button, the HUD
    -- button, the bot, State.resolve_decision) takes the Decks panel down and shows the HUD; a no-op outside
    -- that flow.
    pcall(Setup.reveal_board)
    local ok, err = pcall(Setup.populate_decks_from_table)
    if not ok then
        printToAll(
            "[Setup] Deck scan failed: "
                .. tostring(err)
                .. " -- the game was NOT started. Check that each player's deck is a single TTS Deck "
                .. "object in their zone (no stale/duplicate objects), then click Start the Game again.",
            { 1, 0.3, 0.3 }
        )
        -- resolve_decision already cleared the slot before this callback ran,
        -- so re-raise the prompt or the seat has nothing clickable left. The
        -- retry is safe to repeat because populate_decks_from_table resets
        -- both logical decks up front (it used to only table.insert, so a
        -- second run doubled everything the aborted run had recorded).
        -- Late-bound through Setup.commit_start_game, matching the rehydration
        -- raise at main.lua:78-88; this returns immediately after raising, so
        -- there is no recursion.
        State.set_pending_decision({
            type = "setup_ready",
            player_key = Setup.ready_owner(),
            context = {},
            callback = function()
                Setup.commit_start_game()
            end,
        })
        return
    end
    -- S179: an IMPORTED deck's model tray (Setup.lay_out_imported_standees).
    -- This is the first moment the engine knows that deck -- the importer tile
    -- is mod-side and tells it nothing; the scan above just read it -- and only
    -- a seat whose selection was "none" (the Deck Importer path) qualifies: a
    -- precon seat's Models bag is already laid out. After a reload mid-setup
    -- the selection is gone (a file local) and nothing is laid out; the
    -- claim's pool fallback still covers that seat. pcall'd: nothing here may
    -- block Phases.start_game below.
    local selection = Setup.get_seeker_selection()
    for _, seat in ipairs({ { "red", "player1" }, { "blue", "player2" } }) do
        -- S351: a Decks-screen seat playing a community or custom list was laid out at its unpack; this run adds
        -- nothing then (idempotent) and covers a reload that cut the top-up short. A custom list is private: the
        -- public list below treats it as an imported deck.
        local src = State.players[seat[2]] and State.players[seat[2]].deck_source
        -- (a seat a reload caught mid-build, Setup.check_decks_after_reload: `in_place == false`, laid out from the
        -- deck the scan just read whatever its source says, the box's included)
        if src and (src.kind ~= "official" or src.in_place == false) then
            pcall(Setup.lay_out_imported_standees, seat[2])
            if src.kind == "custom" then
                selection[seat[1]] = "none"
            end
        end
        if src and src.kind ~= "custom" and selection[seat[1]] == nil then
            -- after a reload the selection (a file local) is gone; the saved source names the Seeker
            selection[seat[1]] = src.seeker
        end
        if not (src and src.kind ~= "official") and selection[seat[1]] == "none" then
            pcall(Setup.lay_out_imported_standees, seat[2])
        end
    end
    -- S236: a Seeker box's deck list is public (the AI agent may read it); never an imported deck's.
    pcall(Setup.record_standard_lists, selection)
    -- (S51 CA-36: the Initiative token re-sync for a reloaded game lives in
    -- main.lua's onLoad rehydration block, not here -- this runs pre-bid only.)
    -- Guarded-terminal rule, CONTINUE variant -- deliberately the opposite
    -- decision from the scan above, for the opposite reason: the bid zones are
    -- drop targets that onLoad re-spawns anyway (main.lua:57-62), so losing
    -- them costs a reload at worst, whereas skipping Phases.start_game() below
    -- freezes setup outright. Nothing downstream reads state this call
    -- produces, so continuing cannot bake in a divergence the way a partial
    -- deck scan does.
    if Bridge and Bridge.spawn_bid_zones then
        local ok_zones, zones_err = pcall(Bridge.spawn_bid_zones)
        if not ok_zones then
            printToAll(
                "[Setup] Bid-zone spawn failed: "
                    .. tostring(zones_err)
                    .. " -- starting the game anyway; reload the save to respawn the zones.",
                { 1, 0.5, 0.5 }
            )
        end
    end
    -- Last recompute before the phase machine starts handing prompts out.
    -- main.lua's onLoad recompute already ran, but that was at LOAD time: the
    -- host normally loads the mod alone and the second human joins afterwards,
    -- so load time is exactly when the seat map is least informative. This is
    -- the first moment both players are certainly present, and it is the last
    -- one before the per-seat prompt layer starts mattering. Guarded like
    -- spawn_bid_zones above -- a detection fault must not block start_game;
    -- refresh_hot_seat swallows its own failures and leaves hot seat on.
    if Bridge and Bridge.refresh_hot_seat then
        Bridge.refresh_hot_seat()
    end
    if Phases and Phases.start_game then
        Phases.start_game()
    end
end

---S236 (owner's ruling 2026-12-10; delegated ruling 24): a STANDARD Seeker
---deck's list is public, an imported deck's is not. Records, per seat whose
---selection named a Seeker box (not "none", the Deck Importer path), a copy of
---the deck the start's scan just read (Setup.populate_decks_from_table: the box's
---cards, before any draw) as `State.players[pk].standard_list`; clears it for
---every other seat. Rides the save inside State.players. Read only by the agent
---view (AgentView.standard_deck): the list's card names, never the deck's
---current contents or order. After a reload mid-setup the selection is gone (a
---file local) and nothing is recorded: the agent is then told no list.
---@param selection table { red = key|"none"|nil, blue = key|"none"|nil }
function Setup.record_standard_lists(selection)
    selection = type(selection) == "table" and selection or {}
    for _, seat in ipairs({ { "red", "player1" }, { "blue", "player2" } }) do
        local p = State.players and State.players[seat[2]]
        if p then
            local key = selection[seat[1]]
            if type(key) == "string" and key ~= "none" and type(p.deck) == "table" and #p.deck > 0 then
                local copy = {}
                for i, c in ipairs(p.deck) do
                    copy[i] = c
                end
                p.standard_list = copy
            else
                p.standard_list = nil
            end
        end
    end
end

---Scan physical Deck objects on the table and populate State.players.*.deck.
---Called before Phases.start_game() so the mulligan/bid flow has cards to draw.
---All Deck objects in a player's zone contribute to that player's logical deck,
---and loose Card objects in the zone count as single-card entries.
---
---Idempotent: both logical decks are reset up front so a second scan replaces
---rather than appends. Everything below only table.inserts, so without this a
---repeat run doubled every card already recorded -- reachable from
---commit_start_game's retry after a guarded scan abort, and from main.lua's
---onLoad rehydration prompt (main.lua:77-88) firing after a normal commit.
---Safe to reset here because nothing else writes State.players[pk].deck during
---setup: unpack_deck_box routes physical cards only, and this scan is the sole
---producer of the logical deck.
function Setup.populate_decks_from_table()
    State.players.player1.deck = {}
    State.players.player2.deck = {}

    -- Built key by key: `relic_deck_active` is nil between the S46 teardown and
    -- start_standard's clone, and a nil key in a table constructor is a hard
    -- "table index is nil" error.
    local relic_guids = {}
    if type(Config.GUIDS.relic_deck_template) == "string" then
        relic_guids[Config.GUIDS.relic_deck_template] = true
    end
    if type(Config.GUIDS.relic_deck_template_old) == "string" then
        relic_guids[Config.GUIDS.relic_deck_template_old] = true
    end
    if type(Config.GUIDS.relic_deck_active) == "string" then
        relic_guids[Config.GUIDS.relic_deck_active] = true
    end
    local found = { player1 = 0, player2 = 0 }
    -- Track first Deck object seen per player for Bridge.set_deck_object.
    local primary_deck = { player1 = nil, player2 = nil }
    -- S51 CA-58: cards in each seat's importer "Side Deck", which is skipped.
    local side_deck_cards = { player1 = 0, player2 = 0 }
    -- S51 F8: the skipped "Side Deck" Deck objects per seat, kept so a seat
    -- whose ONLY Deck is a Side Deck can fall back to it after the loop.
    local side_deck_objs = { player1 = {}, player2 = {} }

    ---Merge one Deck object's contents into a seat's logical deck and make it
    ---the seat's primary deck if it has none yet.
    ---@param player_key string
    ---@param deck_obj table
    local function merge_deck(player_key, deck_obj)
        local contained = (deck_obj.getData() or {}).ContainedObjects or {}
        for _, card_info in ipairs(contained) do
            local name = resolve_card_name(card_info.CardID, card_info.Nickname, card_info.CustomDeck)
            local db = CARD_DB and CARD_DB[name]
            local ct = db and db.card_type
            -- A seeker/legacy card still INSIDE a Deck object is
            -- NOT extracted or recorded here (contrast the loose
            -- Card branch below) -- it stays in the logical deck
            -- so logical and physical counts never diverge; see
            -- _warn_deck_contained_asset_card for why.
            if ct == "seeker" or ct == "legacy" then
                _warn_deck_contained_asset_card(player_key, name, ct)
            end
            table.insert(State.players[player_key].deck, name)
            found[player_key] = found[player_key] + 1
        end
        if not primary_deck[player_key] then
            primary_deck[player_key] = deck_obj
        end
    end

    for _, obj in ipairs(getAllObjects()) do
        if not relic_guids[obj.getGUID()] then
            local pos = obj.getPosition()
            local player_key = zone_of(pos.z)
            if player_key then
                -- S51 CA-58: the Deck Importer drops a "Side Deck" at
                -- (+-17, 0.77, +-17), inside the seat's z-half. It is not part
                -- of the drawable deck: merging it padded the logical deck with
                -- cards the physical primary deck does not hold, and when
                -- getAllObjects() listed it first it became the seat's PRIMARY
                -- deck. Skipped by exact name.
                --
                -- S51 F7: a ONE-card sideboard never becomes a Deck (the
                -- importer spawns loose Cards and renameDeck only names a
                -- Deck), so it stays a loose Card with its own card name.
                -- It is recognised by position instead: within
                -- SIDEBOARD_RADIUS of the seat's own sideboard spot.
                --
                -- 2026-12-07: a sideboard Deck is recognised by that position
                -- too. The importer names its piles by a Physics.cast a fixed
                -- number of frames after spawning; with the new deck builder's
                -- slower images the casts ran before the cards had merged, the
                -- piles kept an empty name, and each seat scanned 37 cards
                -- (measured live, two decks with a 7-card sideboard).
                local is_side_deck = false
                local is_side_card = false
                local spot = SIDEBOARD_SPOT[player_key]
                local dx, dz = pos.x - spot.x, pos.z - spot.z
                local on_side_spot = (dx * dx + dz * dz) <= SIDEBOARD_RADIUS * SIDEBOARD_RADIUS
                if obj.type == "Deck" then
                    local ok_name, deck_name = pcall(function()
                        return obj.getName()
                    end)
                    is_side_deck = (ok_name and deck_name == "Side Deck") or on_side_spot
                elseif obj.type == "Card" then
                    is_side_card = on_side_spot
                end
                if is_side_deck then
                    local contained = (obj.getData() or {}).ContainedObjects or {}
                    side_deck_cards[player_key] = side_deck_cards[player_key] + #contained
                    table.insert(side_deck_objs[player_key], obj)
                elseif is_side_card then
                    side_deck_cards[player_key] = side_deck_cards[player_key] + 1
                elseif obj.type == "Deck" then
                    merge_deck(player_key, obj)
                elseif obj.type == "Card" then
                    local data = obj.getData() or {}
                    local name = resolve_card_name(data.CardID, nil, data.CustomDeck)
                    if name == "" then
                        local ok, n = pcall(function()
                            return obj.getName()
                        end)
                        if ok and type(n) == "string" and n ~= "" then
                            name = n
                        else
                            local ok2, nn = pcall(function()
                                return obj.getNickname()
                            end)
                            if ok2 and type(nn) == "string" then
                                name = nn
                            end
                        end
                    end
                    -- Seeker / Legacy cards live on the table at the seeker
                    -- and legacy asset slots (z is inside the draw-deck zone),
                    -- but they are not part of the drawable deck. Record them
                    -- onto State.players[pk] (and register the legacy effect)
                    -- instead of silently dropping them -- this is the only
                    -- path an imported-deck player's legacy/seeker cards go
                    -- through, since they never touch unpack_deck_box.
                    local db = CARD_DB and CARD_DB[name]
                    local ct = db and db.card_type
                    if ct == "seeker" or ct == "legacy" then
                        local ok_guid, obj_guid = pcall(function()
                            return obj.getGUID()
                        end)
                        _record_asset_card(player_key, name, ct, ok_guid and obj_guid or nil)
                    else
                        table.insert(State.players[player_key].deck, name)
                        found[player_key] = found[player_key] + 1
                    end
                end
            end
        end
    end

    -- S51 F8: a seat whose ONLY Deck is named "Side Deck" (a hand-renamed
    -- deck, or an import whose main list failed) would otherwise end with an
    -- empty logical deck and only the generic warning below -- commit_start_game
    -- does not refuse on it. Fall back to the Side Deck as that seat's main deck
    -- and say so. Only when the seat found NOTHING else: no other Deck and no
    -- drawable loose Card.
    for _, pk in ipairs({ "player1", "player2" }) do
        if found[pk] == 0 and not primary_deck[pk] and #side_deck_objs[pk] > 0 then
            for _, side_obj in ipairs(side_deck_objs[pk]) do
                local before = found[pk]
                merge_deck(pk, side_obj)
                side_deck_cards[pk] = side_deck_cards[pk] - (found[pk] - before)
            end
            printToAll(
                string.format(
                    '[Setup] %s has no deck other than its "Side Deck" (%d cards) -- it was used as the '
                        .. "main deck.",
                    pk,
                    found[pk]
                ),
                { 1, 0.6, 0.2 }
            )
        end
    end

    for pk, obj in pairs(primary_deck) do
        if obj and Bridge then
            Bridge.set_deck_object(pk, obj)
        end
    end

    for _, pk in ipairs({ "player1", "player2" }) do
        if side_deck_cards[pk] > 0 then
            printToAll(
                string.format(
                    '[Setup] %s\'s "Side Deck" (%d cards) is not part of the main deck -- the deck scan '
                        .. "skipped it, so it is never drawn from or shuffled.",
                    pk,
                    side_deck_cards[pk]
                ),
                { 1, 0.6, 0.2 }
            )
        end
    end

    printToAll(
        string.format("[Setup] Deck scan: player1=%d cards, player2=%d cards", found.player1, found.player2),
        { 0.7, 0.9, 1 }
    )
    -- 2026-12-07: name the cards the engine has no row for. That includes the
    -- cards marked `unsupported` in data/card_database.json: gen_card_db.py keeps
    -- them out of CARD_DB until their rules are built. The official deck
    -- builder offers cards newer than the engine's set (the two Seeker decks of
    -- November 2026), and a deck holding them used to start with no word about
    -- it. The cards stay in the logical deck: the physical deck holds them, and
    -- the two counts must not diverge. Skipped when CARD_DB is not loaded.
    if CARD_DB then
        for _, seat in ipairs({ { "player1", "Red" }, { "player2", "Blue" } }) do
            local counts, order, unnamed, total = {}, {}, 0, 0
            local known_legacy_in_deck = false
            for _, name in ipairs(State.players[seat[1]].deck) do
                local row = CARD_DB[name]
                if row and row.card_type == "legacy" then
                    known_legacy_in_deck = true
                end
                if not row then
                    total = total + 1
                    if name == "" then
                        unnamed = unnamed + 1
                    else
                        if not counts[name] then
                            counts[name] = 0
                            table.insert(order, name)
                        end
                        counts[name] = counts[name] + 1
                    end
                end
            end
            if total > 0 then
                local parts = {}
                for _, name in ipairs(order) do
                    table.insert(parts, counts[name] > 1 and (name .. " x" .. counts[name]) or name)
                end
                if unnamed > 0 then
                    table.insert(parts, unnamed .. " with no name")
                end
                local noun = total == 1 and "1 card " or (total .. " cards ")
                -- S201 fix round: the starting echo is the legacy's echo_cost
                -- (_record_asset_card), so a seat whose legacy is unknown starts
                -- with 0. An unknown card has no card type here (its row, if
                -- any, is in data/, not CARD_DB), so which one was the legacy
                -- cannot be told; say it when the seat has no legacy at all. A
                -- known legacy left inside the deck has its own warning
                -- (_warn_deck_contained_asset_card). Before the game the legacy
                -- is the only writer of a seat's echo, so no legacy is 0 echo.
                local pl = State.players[seat[1]]
                local echo_note = ""
                if not pl.legacy_card and not known_legacy_in_deck then
                    echo_note = " " .. seat[2] .. " has no supported legacy, so " .. seat[2] .. " starts with 0 echo."
                end
                printToAll(
                    "[Setup] "
                        .. seat[2]
                        .. "'s deck has "
                        .. noun
                        .. "the rules engine does not support yet: "
                        .. table.concat(parts, ", ")
                        .. ". The engine cannot apply their rules; to play with them, turn the Rules engine off."
                        .. echo_note,
                    { 1, 0.6, 0.2 }
                )
                if broadcastToAll then
                    broadcastToAll(
                        seat[2] .. "'s deck has " .. noun .. "the rules engine does not support yet (see chat).",
                        { 1, 0.6, 0.2 }
                    )
                end
            end
        end
    end
    if found.player1 == 0 or found.player2 == 0 then
        printToAll(
            "[Setup] WARNING: a player deck was not found. Make sure each player's deck is a "
                .. "TTS Deck object placed at z < -5 (Red) or z > 5 (Blue) before advancing.",
            { 1, 0.6, 0.2 }
        )
    end
end

---S351: replace a seat's unpacked box deck by the list `opts.cards` (a community or custom deck), then call
---`finalize` once. False (nothing done) when no list was asked for. The new deck is tracked for the PLAY AGAIN
---teardown. A list that cannot be built leaves the box deck, says so, and records the seat as playing the box deck.
---@param deck_obj table the box Deck, its Seeker and Legacy already taken out
---@param player_color string
---@param opts table|nil { cards = { [name] = copies }, faces = { [name] = url } }
---@param finalize function
---@return boolean asked
function Setup._replace_deck_if_asked(deck_obj, player_color, opts, finalize)
    if type(opts) ~= "table" or type(opts.cards) ~= "table" or not (DeckBuild and DeckBuild.replace_box_deck) then
        return false
    end
    local pk = player_color == "Red" and "player1" or "player2"
    local done = false
    local function on_done(obj, why)
        if done then
            return
        end
        done = true
        if obj then
            table.insert(cloned_objects, obj)
        else
            -- (a build that faulted after taking the box deck away leaves a destroyed handle: never shuffled, and
            -- the chat does not claim the box deck is played)
            local gone = false
            pcall(function()
                gone = deck_obj.isDestroyed ~= nil and deck_obj.isDestroyed() == true
            end)
            printToAll(
                "[Setup] "
                    .. player_color
                    .. ": the chosen deck could not be built ("
                    .. tostring(why)
                    .. (gone and "); the box deck is gone too: start a new game." or "); the box deck is played."),
                { 1, 0.5, 0.3 }
            )
            local src = State.players[pk] and State.players[pk].deck_source
            if src then
                src.kind, src.name = "official", "Official"
                local lists = DeckBuild.lists_for and DeckBuild.lists_for(src.seeker)
                src.cards = lists and lists.official and lists.official.cards or nil
            end
            if not gone then
                pcall(function()
                    if not (rawget(_G, "Lesson") and Lesson.on) then
                        deck_obj.shuffle()
                    end
                end)
            end
            -- U21: the Hard connector was told this seat's deck at Ready (DecksUI.confirm); it now plays the box
            -- deck, so it is told again, with the same style
            local style = Setup._decks_style and Setup._decks_style[pk]
            local link = rawget(_G, "AgentLink")
            if style and src and type(link) == "table" and link.on_hard_style_ready then
                pcall(link.on_hard_style_ready, style, src.seeker, { kind = "official", name = "Official" })
            end
        end
        finalize()
    end
    local ok, err = pcall(DeckBuild.replace_box_deck, pk, opts.cards, on_done, {
        deck = deck_obj,
        faces = opts.faces,
        shuffle = not (rawget(_G, "Lesson") and Lesson.on),
    })
    if not ok then
        on_done(nil, err)
    end
    return true
end

---Classify a card in a seeker deck for routing during unpack.
---Only explicit card_type == "seeker"/"legacy" from CARD_DB (via CARD_ID_MAP)
---is routed; unmapped CardIDs stay in the deck. CARD_ID_MAP gaps are a
---build-time problem (see scripts/build_card_id_map.py).
---@param card_info table Entry from deck_obj.getData().ContainedObjects
---@return string|nil "seeker" / "legacy" / nil (stays in deck)
local function classify_seeker_deck_card(card_info)
    local cid = card_info.CardID
    local mapped = CARD_ID_MAP and CARD_ID_MAP[cid]
    if not mapped then
        return nil
    end
    local db = CARD_DB and CARD_DB[mapped]
    local ct = db and db.card_type or nil
    if ct == "legacy" then
        return "legacy"
    end
    if ct == "seeker" then
        return "seeker"
    end
    return nil
end

---Destroy an object a seeker-box take handed back AFTER a new-game reset.
---
---S46 F9: every take callback below returns early when the game that scheduled
---it is gone (`same_game()`), and it used to return BEFORE tracking the object
----- so a PLAY AGAIN -> Yes landing mid-unpack left the taken models bag, the
---models, the terrain bag, the deck and the extracted cards on the table,
---untracked, for game 2's scanners. The object is live (it was handed to us this
---frame), so destroying it is safe; pcall'd because this sits inside a TTS
---callback that must not throw.
---@param obj userdata|nil
local function _discard_stale_take(obj)
    if obj and destroyObject then
        pcall(function()
            destroyObject(obj)
        end)
    end
end

---Unpack a seeker deck box for a player. The shipped seeker bags contain
---three top-level items: a Deck, a "Models" sub-bag of Custom_Model standees,
---and a "Terrain" sub-bag of Custom_Token terrain tiles. The Deck additionally
---carries the Seeker and Legacy cards mixed in with the deckbuilder cards.
---
---This function fans them out onto the asset slots for the given player:
---the Models bag is unpacked into a grid, the Terrain bag is parked at the
---terrain_bag slot, and the Deck is placed at the deck slot after pulling
---the Seeker and Legacy cards out to their display positions.
---@param guid string GUID of the original deck box
---@param player_color string "Red" or "Blue"
---@param on_complete function|nil Called when all items are placed
---@param on_progress function|nil Called with the share done (0..1) as items
---  and standees land; for the loading overlay's bar only. pcall'd, so it can
---  never break the unpack.
function Setup.unpack_deck_box(guid, player_color, on_complete, on_progress, opts)
    local source = getObjectFromGUID(guid)
    if not source then
        printToAll("[Setup] Deck box not found: " .. guid, { 1, 0.3, 0.3 })
        if on_complete then
            on_complete()
        end
        return
    end

    local assets = ASSET_POSITIONS[player_color]
    local temp_z = player_color == "Red" and -30 or 30
    local bag = source.clone({ position = { -45, 2.69, temp_z } })
    -- S46 F9: TRACKED, so a PLAY AGAIN -> Yes during the multi-second unpack
    -- lets the teardown destroy the seat's box clone. On the normal path
    -- finalize_item destructs it and sweep 2 skips the dead handle.
    table.insert(cloned_objects, bag)

    -- 🔴 THE UNPACK IS THE LONGEST DEFERRED CHAIN IN THE ENGINE, and
    -- `Setup.confirm_seeker_selection` activates `playAgainPanel` BEFORE it
    -- schedules this -- so PLAY AGAIN is on screen for the whole multi-second
    -- unpack. One capture, checked at every deferred boundary below: the deck
    -- callback writes `legacy_card` / `echo` / `seeker_card` and
    -- `Bridge._card_owners`, the terrain callback writes a placement tray, and
    -- `finalize_item` is the funnel that runs `on_complete` -- which raises
    -- `setup_ready`, whose callback is `Setup.commit_start_game()`. Landing that
    -- in an engine that reset seconds earlier needs no race at all.
    local same_game = State.epoch_gate()

    -- Wait a frame for the clone to fully spawn
    Wait.frames(function()
        if not same_game() then
            return
        end
        local contents = bag.getObjects()
        local item_count = #contents
        local items_done = 0
        local models = {}
        -- The loading bar: whole items done, plus the Models bag's share of
        -- standees taken while it is still in flight (its slowest item).
        local models_partial = 0
        local function report_progress()
            if on_progress and item_count > 0 then
                pcall(on_progress, (items_done + models_partial) / item_count)
            end
        end

        local function finalize_item()
            -- ⚠️ THE ONE BELT-AND-BRACES GUARD IN THIS CHAIN, and it is stated
            -- rather than assumed: every route into finalize_item is already
            -- guarded one boundary upstream (the models settle, the per-model
            -- take, the terrain settle, the deck callback, the card extract), so
            -- an independent mutation of THIS line alone is silent -- measured.
            -- It stays because this is the funnel that runs Setup.place_models
            -- and on_complete, and a future unguarded route into it would
            -- otherwise reach both.
            if not same_game() then
                return
            end
            items_done = items_done + 1
            report_progress()
            if items_done >= item_count then
                Setup.place_models(models, player_color)
                bag.destruct()
                if on_complete then
                    on_complete()
                end
            end
        end

        -- Staging x/z per player so Red and Blue don't collide at the same
        -- off-table coordinates while their sub-bags are being unpacked.
        local stage_x = player_color == "Red" and -50 or -60
        local stage_base_z = temp_z

        for i, info in ipairs(contents) do
            local z_stage = stage_base_z + (i - 1) * 2
            -- Bag.getObjects() returns the child's nickname in the `name`
            -- field for nested bags (both `name` and `nickname` hold the
            -- user-facing name, not the TTS type), so match on the nickname
            -- rather than on the type string "Bag".
            local is_models_bag = info.name == "Models" or info.nickname == "Models"
            local is_terrain_bag = info.name == "Terrain" or info.nickname == "Terrain"
            local is_deck = info.name == "Deck"

            if is_models_bag then
                -- Take standees directly to their final grid position in
                -- parallel, one takeObject per model keyed by guid. Direct
                -- grid placement keeps them well away from the open Models
                -- bag (avoids physics re-absorption) and explicit guids
                -- avoid the top-of-bag race that would otherwise drop takes
                -- under concurrent firing.
                local cfg = MODEL_CONFIG[player_color]
                bag.takeObject({
                    guid = info.guid,
                    position = { stage_x, 1.5, z_stage },
                    callback_function = function(models_bag)
                        if not same_game() then
                            _discard_stale_take(models_bag)
                            return
                        end
                        table.insert(cloned_objects, models_bag)
                        Wait.frames(function()
                            if not same_game() then
                                return
                            end
                            local sub = models_bag.getObjects()
                            local sub_total = #sub
                            if sub_total == 0 then
                                models_bag.destruct()
                                finalize_item()
                                return
                            end
                            local taken = 0
                            for j, m in ipairs(sub) do
                                local row = math.floor((j - 1) / cfg.columns)
                                local col = (j - 1) % cfg.columns
                                local grid_pos = {
                                    cfg.start[1] + col * cfg.dx,
                                    cfg.start[2],
                                    cfg.start[3] + row * cfg.dz,
                                }
                                models_bag.takeObject({
                                    guid = m.guid,
                                    position = grid_pos,
                                    rotation = { 0, 0, 0 },
                                    callback_function = function(model_obj)
                                        if not same_game() then
                                            _discard_stale_take(model_obj)
                                            return
                                        end
                                        table.insert(cloned_objects, model_obj)
                                        table.insert(models, model_obj)
                                        taken = taken + 1
                                        if taken >= sub_total then
                                            models_partial = 0
                                            models_bag.destruct()
                                            finalize_item()
                                        else
                                            models_partial = taken / sub_total
                                            report_progress()
                                        end
                                    end,
                                })
                            end
                        end, 3)
                    end,
                })
            elseif is_terrain_bag then
                bag.takeObject({
                    guid = info.guid,
                    position = assets.terrain_bag.position,
                    rotation = assets.terrain_bag.rotation,
                    callback_function = function(terrain_bag)
                        if not same_game() then
                            _discard_stale_take(terrain_bag)
                            return
                        end
                        table.insert(cloned_objects, terrain_bag)
                        -- Unpack the bag onto the player's tray immediately,
                        -- matching the unpack-at-setup convention used for
                        -- models. The empty bag stays on the table; both it
                        -- and any unplaced pieces are destructed in
                        -- Placement.complete (deploy zone needs to be clear).
                        Wait.frames(function()
                            if not same_game() then
                                return
                            end
                            local pk = (player_color == "Red") and "player1" or "player2"
                            if Placement and Placement.capture_terrain_tray then
                                pcall(function()
                                    Placement.capture_terrain_tray(terrain_bag, pk)
                                end)
                            end
                            finalize_item()
                        end, 3)
                    end,
                })
            elseif is_deck then
                bag.takeObject({
                    guid = info.guid,
                    position = assets.deck.position,
                    rotation = assets.deck.rotation,
                    callback_function = function(deck_obj)
                        if not same_game() then
                            _discard_stale_take(deck_obj)
                            return
                        end
                        table.insert(cloned_objects, deck_obj)
                        local contained = (deck_obj.getData() or {}).ContainedObjects or {}
                        local to_extract = {}
                        local pk = player_color == "Red" and "player1" or "player2"
                        for _, card_info in ipairs(contained) do
                            local slot = classify_seeker_deck_card(card_info)
                            if slot then
                                table.insert(to_extract, { guid = card_info.GUID, slot = slot })
                                if slot == "legacy" then
                                    local name = CARD_ID_MAP and CARD_ID_MAP[card_info.CardID]
                                    if name and name ~= "" then
                                        State.players[pk].legacy_card = name
                                        -- Register the legacy's global effect NOW — it must be
                                        -- live for this session, not only after a save/load
                                        -- round-trip through EffectRegistry.rehydrate_after_load
                                        -- (which only runs from main.lua's onLoad). Guarded by
                                        -- register_legacy's own (player, legacy) idempotency, so
                                        -- a later rehydrate in the same session is a no-op here.
                                        -- pcall-wrapped like the capture_terrain_tray call above:
                                        -- this sits on the path to finalize_item(), and a throw
                                        -- here must not abort the takeObject callback -- that
                                        -- would strand pending_unpacks and hang setup with no
                                        -- "Start the Game" prompt.
                                        if EffectRegistry and EffectRegistry.register_legacy then
                                            local legacy_ok, legacy_err = pcall(function()
                                                EffectRegistry.register_legacy(pk, name)
                                            end)
                                            if not legacy_ok then
                                                printToAll(
                                                    "[Setup] register_legacy failed for "
                                                        .. tostring(name)
                                                        .. ": "
                                                        .. tostring(legacy_err),
                                                    { 1, 0.3, 0.3 }
                                                )
                                            end
                                        end
                                        local db = CARD_DB and CARD_DB[name]
                                        if db and db.echo_cost then
                                            State.players[pk].echo = db.echo_cost
                                            if UI_Engine and UI_Engine.update then
                                                UI_Engine.update()
                                            end
                                        end
                                    end
                                elseif slot == "seeker" then
                                    -- Track seeker card name so deploy
                                    -- detection (Bridge.detect_zone_card) can
                                    -- resolve a dragged seeker that lives at
                                    -- the seeker zone slot, not the hand.
                                    -- Note: GUID tagging happens in the
                                    -- takeObject callback below — TTS may
                                    -- regenerate the GUID when the card
                                    -- comes out of a cloned bag/deck, so
                                    -- card_info.GUID is unreliable here.
                                    local name = CARD_ID_MAP and CARD_ID_MAP[card_info.CardID]
                                    if name and name ~= "" then
                                        State.players[pk].seeker_card = name
                                    end
                                end
                            end
                        end
                        if #to_extract == 0 then
                            if Setup._replace_deck_if_asked(deck_obj, player_color, opts, finalize_item) then
                                return
                            end
                            -- S244: a lesson keeps the deck in its printed order (deterministic).
                            if not (rawget(_G, "Lesson") and Lesson.on) then
                                deck_obj.shuffle()
                            end
                            finalize_item()
                            return
                        end
                        -- Sequentialize to avoid TTS dropping concurrent
                        -- takeObject callbacks under load.
                        local idx = 1
                        local seeker_stack = 0
                        local function extract_next()
                            if idx > #to_extract then
                                -- S351: a community or custom list replaces the box's deck here, after its
                                -- Seeker and Legacy are out (DeckBuild.replace_box_deck shuffles the new one)
                                if Setup._replace_deck_if_asked(deck_obj, player_color, opts, finalize_item) then
                                    return
                                end
                                if not (rawget(_G, "Lesson") and Lesson.on) then
                                    deck_obj.shuffle() -- S244: not in a lesson
                                end
                                finalize_item()
                                return
                            end
                            local item = to_extract[idx]
                            local target = assets[item.slot]
                            local pos = { target.position[1], target.position[2], target.position[3] }
                            if item.slot == "seeker" then
                                pos[2] = pos[2] + seeker_stack * 0.4
                                seeker_stack = seeker_stack + 1
                            end
                            local extracting_seeker = item.slot == "seeker"
                            deck_obj.takeObject({
                                guid = item.guid,
                                position = pos,
                                rotation = target.rotation,
                                callback_function = function(card_obj)
                                    if not same_game() then
                                        _discard_stale_take(card_obj)
                                        return
                                    end
                                    table.insert(cloned_objects, card_obj)
                                    -- Tag seeker GUID against player_key so
                                    -- Bridge.detect_zone_card can resolve
                                    -- the owner on drag-drop. Use the
                                    -- actual card_obj GUID (post-extract)
                                    -- since cloned-bag take regenerates.
                                    if extracting_seeker and Bridge then
                                        local ok_g, g = pcall(function()
                                            return card_obj.getGUID()
                                        end)
                                        if ok_g and type(g) == "string" and g ~= "" then
                                            Bridge._card_owners = Bridge._card_owners or {}
                                            Bridge._card_owners[g] = pk
                                        end
                                    end
                                    idx = idx + 1
                                    extract_next()
                                end,
                            })
                        end
                        extract_next()
                    end,
                })
            else
                -- Unexpected top-level item — drop it on the staging area so it
                -- is not lost, and log a warning for investigation.
                printToAll(
                    string.format(
                        "[Setup] Unexpected item in %s seeker bag: name=%q nickname=%q",
                        player_color,
                        tostring(info.name),
                        tostring(info.nickname)
                    ),
                    { 1, 0.6, 0.2 }
                )
                bag.takeObject({
                    guid = info.guid,
                    position = { stage_x, 1.5, z_stage },
                    callback_function = function(obj)
                        if not same_game() then
                            _discard_stale_take(obj)
                            return
                        end
                        table.insert(cloned_objects, obj)
                        finalize_item()
                    end,
                })
            end
        end
    end, 3)
end

---Arrange models in a grid for a player.
---@param models table Array of TTS model objects
---@param player_color string "Red" or "Blue"
function Setup.place_models(models, player_color)
    local cfg = MODEL_CONFIG[player_color]
    for i, model in ipairs(models) do
        local row = math.floor((i - 1) / cfg.columns)
        local col = (i - 1) % cfg.columns
        local pos = {
            cfg.start[1] + col * cfg.dx,
            cfg.start[2],
            cfg.start[3] + row * cfg.dz,
        }
        model.setPosition(pos)
        model.setRotation({ 0, 0, 0 })
        -- Record the grid slot in GMNotes so Bridge.return_standee_to_origin
        -- can send the standee back here on defeat. Units may return from
        -- the discard pile, so we keep the model alive and re-deployable.
        pcall(function()
            model.setGMNotes(string.format("origin:%.3f,%.3f,%.3f", pos[1], pos[2], pos[3]))
        end)
    end
end

-- ============================================================
-- S179: the imported deck's model tray
-- ============================================================
--
-- A seat that skips seeker selection never runs Setup.unpack_deck_box, so no
-- Models bag of its is unpacked and Setup.place_models writes no origin. What it
-- has instead is whatever the mod's Deck Importer tile laid out: the tile
-- (mod_extracts/new_importer_script.lua and deck_spawner_script.lua) takes one
-- mini per UNIT card of the imported list out of a CLONE of the Miniature Pool
-- and drops it beside the seat's deck (Red from (20, 3, -17), Blue from
-- (-20, 3, 17), rows of five) -- with no origin GMNote, no seeker mini (the
-- seeker is not a "unit" in the importer's list), and nothing for a unit the
-- clone has no mini of.

---Mini-taking counts in flight per seat and card (an async pool take not yet
---landed), so a second layout run in the same frames adds nothing. Setup is not
---an agent-snapshot root.
---@type table<string, table<string, integer>>
Setup._layout_in_flight = Setup._layout_in_flight or {}

---Lay out the model tray of an IMPORTED deck so it reads as a precon's: one
---idle standee per unit card of `player_key`'s logical deck (duplicates
---included) plus its seeker, each in the seat's model tray with an origin.
---  1. A model already on the table for that card counts: one of this seat's
---     tray (its origin, Bridge.standee_tray_owner), or an origin-less one
---     standing off the battlefield on this seat's side (the importer's) --
---     which is ADOPTED in place: its spot becomes its origin, so a defeat
---     sends it back there, the claim ranks it parked, and Answer the Call's
---     door accepts it. Bridge's tray-slot allocator keeps clear of it
---     (Bridge.STANDEE_TRAY_CLEARANCE).
---  2. Every card still short gets a mini from the Miniature Pool, parked at
---     the seat's next free tray slot (Bridge.take_standee_from_pool).
---  3. One chat line names the cards the pool had no mini for.
---Idempotent (a second run, a reload, a card already on the table add nothing;
---takes in flight count). Never throws. `on_done(summary)` fires once every
---take has answered (at once when there was none).
---@param player_key string
---@param on_done fun(summary: table)|nil
---@return table summary { wanted, present, adopted, requested, missing = string[] }
function Setup.lay_out_imported_standees(player_key, on_done)
    local summary = { wanted = 0, present = 0, adopted = 0, requested = 0, missing = {} }
    -- 1 for the scan itself: a take answered inline must not finish the run
    -- while later takes are still to be asked for.
    local outstanding = 1
    local finished = false
    local missing_seen = {}
    local function finish()
        if finished or outstanding > 0 then
            return
        end
        finished = true
        if #summary.missing > 0 and printToAll then
            table.sort(summary.missing)
            local p = State.players[player_key]
            local who = (p and p.color) or player_key
            pcall(
                printToAll,
                "[Setup] "
                    .. who
                    .. ": no mini in the Miniature Pool for "
                    .. table.concat(summary.missing, ", ")
                    .. " -- place a model for each by hand.",
                { 1, 0.6, 0.2 }
            )
            -- a line asking the seat to repair by hand raises the attention
            -- signal (S92 RP-10)
            if State.note_attention then
                State.note_attention({
                    source = "Imported model tray",
                    card = summary.missing[1],
                    seat = player_key,
                    class = "desync",
                    believed = "a model in the tray for every unit card",
                })
            end
        end
        if on_done then
            pcall(on_done, summary)
        end
    end
    local ok, err = pcall(function()
        local p = State.players and State.players[player_key]
        if not p or not (Bridge and Bridge.is_standee_object and Bridge.standee_name_matches) then
            return
        end
        local want, order = {}, {}
        local function add(name)
            if type(name) ~= "string" or name == "" then
                return
            end
            if not want[name] then
                want[name] = 0
                order[#order + 1] = name
            end
            want[name] = want[name] + 1
            summary.wanted = summary.wanted + 1
        end
        for _, name in ipairs(p.deck or {}) do
            local c = CARD_DB and CARD_DB[name]
            if c and c.card_type == "unit" then
                add(name)
            end
        end
        if p.seeker_card then
            add(p.seeker_card)
        end
        table.sort(order)
        local flight = Setup._layout_in_flight[player_key] or {}
        Setup._layout_in_flight[player_key] = flight
        local have = {}
        for _, name in ipairs(order) do
            have[name] = flight[name] or 0
        end
        local held = {}
        for _, u in pairs(State.units or {}) do
            if type(u) == "table" and type(u.guid) == "string" then
                held[u.guid] = true
            end
        end
        local ok_all, objs = pcall(getAllObjects)
        for _, obj in ipairs((ok_all and type(objs) == "table") and objs or {}) do
            -- (a stale object faults inside the pcall and is skipped)
            pcall(function()
                if not Bridge.is_standee_object(obj) then
                    return
                end
                local name = obj.getName()
                local card = nil
                for _, c in ipairs(order) do
                    if have[c] < want[c] and Bridge.standee_name_matches(name, c) then
                        card = c
                        break
                    end
                end
                if not card then
                    return
                end
                local owner = Bridge.standee_tray_owner(obj)
                if owner == player_key or (owner == nil and held[obj.getGUID()]) then
                    have[card] = have[card] + 1
                    summary.present = summary.present + 1
                    return
                end
                if owner ~= nil then
                    return
                end
                -- origin-less: adopt only the importer's (this side, off the field:
                -- Bridge.adoptable_tray_spot, the drop door's rule too)
                local pos = obj.getPosition()
                if Bridge.adoptable_tray_spot(player_key, pos) then
                    Bridge.adopt_standee_origin(obj, pos)
                    have[card] = have[card] + 1
                    summary.present = summary.present + 1
                    summary.adopted = summary.adopted + 1
                end
            end)
        end
        for _, card in ipairs(order) do
            for _ = 1, want[card] - have[card] do
                outstanding = outstanding + 1
                summary.requested = summary.requested + 1
                flight[card] = (flight[card] or 0) + 1
                local answered = false
                local function answer(success)
                    if answered then
                        return
                    end
                    answered = true
                    flight[card] = math.max(0, (flight[card] or 1) - 1)
                    if not success and not missing_seen[card] then
                        missing_seen[card] = true
                        summary.missing[#summary.missing + 1] = card
                    end
                    outstanding = outstanding - 1
                    finish()
                end
                local ok_take = pcall(Bridge.take_standee_from_pool, card, player_key, function(success)
                    answer(success)
                end)
                if not ok_take then
                    answer(false)
                end
            end
        end
    end)
    if not ok and printToAll then
        pcall(printToAll, "[Setup] imported model layout failed: " .. tostring(err), { 1, 0.5, 0.5 })
    end
    outstanding = outstanding - 1
    finish()
    return summary
end

---The Deck Importer's instructions and its button, for a seat on "custom deck" (S253; owner, 2026-12-16): the
---mod's Tooltip window below the engine's prompt strip (it sat under SETUP READY), titled "Deck Importer", tall
---enough for the whole text, and the DECK IMPORTER button wide enough for its label on one line (it wrapped onto
---three). The heights are set only when the window's text row has its id (UI_Engine.name_tooltip_row): a taller
---scroll area alone draws the text over the title (seen live).
function Setup.show_importer_help()
    UI.setAttribute("deckNewSpawnerPanel", "active", "true")
    UI.setAttribute("deckNewSpawnerPanel", "width", "180")
    UI.setAttribute("deckNewSpawnerPanel", "height", "44")
    UI.setAttribute("deckNewSpawnerPanel", "offsetXY", "-20 -140")
    UI.setAttribute("deckNewSpawnerButton", "width", "180")
    UI.setAttribute("deckNewSpawnerButton", "height", "44")
    -- Play Again sits under the importer button in the mod's layout (at -180); the importer button moved down
    -- for the taller window and covered it (owner, 2026-12-16), so Play Again moves down as well.
    UI.setAttribute("playAgainPanel", "offsetXY", "-20 -210")
    UI.setAttribute("tooltipWindow", "active", "true")
    UI.setAttribute("tooltipWindow", "offsetXY", "-30 -290")
    UI.setAttribute("tooltipTitle", "text", "Deck Importer")
    if UI_Engine and UI_Engine._tooltip_row_named == true then
        UI.setAttribute("tooltipWindow", "height", "350")
        UI.setAttribute("tooltipTextRow", "preferredHeight", "290")
        UI.setAttribute("tooltipTextScroll", "height", "290")
    end
    local tip = "To import a deck, visit the official "
        .. "deckbuilder at https://malediction.gg/play-network/decks."
        .. "\n\nAfter you've built your deck, open it, click "
        .. "'Export Deck', then click 'JSON URL' to copy its link."
        .. "\n\nWith the link in hand, click 'DECK IMPORTER', "
        .. "left-click the URL input on the importer tile, "
        .. "paste your link and press 'Import Deck'."
    UI.setAttribute("tooltipText", "text", tip)
end

---Confirm seeker selections and unpack chosen deck boxes.
function Setup.confirm_seeker_selection()
    Setup._auto_pick_bot_seekers()
    local red_key = seeker_selection.red
    local blue_key = seeker_selection.blue

    if not red_key and not blue_key then
        printToAll("Select at least one seeker, or Skip for both.", { 1, 0.7, 0.2 })
        return
    end

    -- Hide seeker panel
    UI.setAttribute("seekerPanel", "active", "false")
    Setup.stop_seeker_art_retries()

    -- Only show deck importer/tooltip if someone skipped seeker selection.
    -- v14.2.2: deckSpawnerPanel is deprecated (the author moved it onto
    -- playAgainPanel's slot, so activating it overlaps that panel); the
    -- importer flow now runs through deckNewSpawnerPanel. Its button summons
    -- the New Importer tiles — see showNewDeckSpawner in setup_compat.lua.
    -- The deck builder (malediction.gg/play-network/decks since 2026-12-07)
    -- copies a full link; the tile requests it as pasted.
    local anyone_skipped = red_key == "none" or blue_key == "none"
    if anyone_skipped then
        Setup.show_importer_help()
    end
    UI.setAttribute("playAgainPanel", "active", "true")

    -- Mark setup as started (prevents re-showing menu on reload)
    State.setup_started = true

    -- Show engine HUD
    if UI_Engine then
        UI_Engine.show()
        UI_Engine.update()
    end

    -- Spawn discard/banish pile label markers. onLoad skipped this because
    -- setup_started was still false; now that the game is officially starting
    -- we need the labels in-world.
    if Bridge and Bridge.spawn_pile_labels then
        Bridge.spawn_pile_labels()
    end

    -- Unpack selected deck boxes. Surface the "Start the Game" prompt only
    -- AFTER every selected seeker box finishes unpacking — unpack is async
    -- (Wait + callbacks), and queueing the prompt eagerly let the player
    -- click Start while decks were still being routed into hands / piles,
    -- which then ran bidding against partial decks. Deck-importer-only
    -- flow has no unpack to wait for and surfaces the prompt immediately.
    local red_guid = red_key and red_key ~= "none" and SEEKER_BY_KEY[red_key] and SEEKER_BY_KEY[red_key].guid
    local blue_guid = blue_key and blue_key ~= "none" and SEEKER_BY_KEY[blue_key] and SEEKER_BY_KEY[blue_key].guid

    -- 🔴 The PLAY AGAIN button is already on screen (activated above, before
    -- this function schedules anything), and the unpack below takes seconds. A
    -- press inside that window resets the engine and puts the main menu up --
    -- and then THIS raises `setup_ready`, whose callback is
    -- `Setup.commit_start_game()`, against the game nobody has started. One
    -- capture for the whole function; `Setup.unpack_deck_box` takes its own for
    -- the writes inside the unpack chain.
    local same_game = State.epoch_gate()

    -- The loading overlay (lua/loading.lua): up from here until the Start
    -- the Game prompt is raised, with the bar following the unpack. It only
    -- covers the screen; nothing below waits on it.
    local seats = {}
    if red_guid then
        seats[#seats + 1] = "Red"
    end
    if blue_guid then
        seats[#seats + 1] = "Blue"
    end
    local loading_id = nil
    if #seats > 0 and Loading and Loading.begin then
        loading_id = Loading.begin("seekers", seats)
    end
    local function _seat_progress(color)
        return function(fraction)
            if Loading and Loading.set_part then
                Loading.set_part(loading_id, color, fraction)
            end
        end
    end

    local pending_unpacks = 0
    -- S423: one setup_ready per confirm. The unpacks' end raises it after the game's own loading
    -- (Loading.when_assets_ready), or the failsafe does when it fires during that wait (the wait then stops);
    -- whichever comes second raises nothing.
    local raised = false
    local function _show_setup_ready_prompt()
        -- Before the epoch check: a reset in between already cancelled this
        -- session (Setup.reset_logical_state), so this is then a no-op.
        if Loading and Loading.finish then
            Loading.finish(loading_id)
        end
        if not same_game() or raised then
            return
        end
        raised = true
        State.set_pending_decision({
            type = "setup_ready",
            player_key = Setup.ready_owner(),
            context = {},
            callback = function()
                Setup.commit_start_game()
            end,
        })
    end
    local function _maybe_show_setup_ready()
        if pending_unpacks > 0 then
            return
        end
        -- S423: after the game has loaded the pictures and models just spawned
        if Loading and Loading.when_assets_ready then
            Loading.when_assets_ready(loading_id, _show_setup_ready_prompt)
        else
            _show_setup_ready_prompt()
        end
    end

    -- A throw while scheduling an unpack takes the overlay down with it, then
    -- propagates exactly as before.
    local function _unpack(guid, color, on_complete)
        local ok, err = pcall(Setup.unpack_deck_box, guid, color, on_complete, _seat_progress(color))
        if not ok then
            if Loading and Loading.finish then
                Loading.finish(loading_id)
            end
            error(err, 0)
        end
    end

    if red_guid then
        pending_unpacks = pending_unpacks + 1
        local red_name = SEEKER_BY_KEY[red_key].name
        printToAll("Red: unpacking " .. red_name .. "...", { 1, 0.4, 0.4 })
        _unpack(red_guid, "Red", function()
            printToAll("Red: " .. red_name .. " ready!", { 0.2, 1, 0.2 })
            _seat_progress("Red")(1)
            pending_unpacks = pending_unpacks - 1
            _maybe_show_setup_ready()
        end)
    end

    if blue_guid then
        pending_unpacks = pending_unpacks + 1
        local blue_name = SEEKER_BY_KEY[blue_key].name
        printToAll("Blue: unpacking " .. blue_name .. "...", { 0.4, 0.4, 1 })
        _unpack(blue_guid, "Blue", function()
            printToAll("Blue: " .. blue_name .. " ready!", { 0.2, 1, 0.2 })
            _seat_progress("Blue")(1)
            pending_unpacks = pending_unpacks - 1
            _maybe_show_setup_ready()
        end)
    end

    if not red_guid and not blue_guid then
        printToAll("No seekers selected. Use the Deck Importer!", { 1, 0.7, 0.2 })
        _show_setup_ready_prompt()
    end

    -- Armed last: an unpack that finished inline has already hidden it.
    -- S423: a timeout during the wait for the game's loading (every unpack done; the wait of a timed-out session
    -- runs nothing) raises Start here; while a seat still unpacks, its late callback does, as before.
    if Loading and Loading.arm_failsafe then
        Loading.arm_failsafe(loading_id, nil, function()
            if pending_unpacks == 0 then
                _show_setup_ready_prompt()
            end
        end)
    end
end

-- ============================================================
-- S351: the Decks screen's start flow (lua/decks_ui.lua)
-- ============================================================
--
-- Confirm Seekers -> the Decks screen (Setup.open_decks) -> every human half Ready -> Setup.confirm_decks: the
-- unpack of today, per seat, with a community or custom list replacing the box's deck (DeckBuild.replace_box_deck)
-- and its models topped up (Setup.lay_out_imported_standees); the bar runs inside the Decks panel; the setup_ready
-- decision is raised as before and the panel shows START THE GAME for it. Its answer (the big button, onDecisionBtn1,
-- the bot, State.resolve_decision) runs Setup.commit_start_game, whose first step Setup.reveal_board takes the panel
-- down and shows the HUD and PLAY AGAIN. The lessons, the tutorial, the engine switched off and a seat left on the old
-- "none" pick (old drivers) keep the old path, Setup.confirm_seeker_selection, unchanged.

---The seat that owns every setup_ready raise here (State.setup_ready_owner: a human's whenever there is one, so the
---bot or the agent never reveals the board for a human; owner, 2026-12-27). Red when State has no such helper.
---@return string player_key
function Setup.ready_owner()
    if State and State.setup_ready_owner then
        return State.setup_ready_owner()
    end
    return "player1"
end

---The Hard opponent's style per seat at the last Decks confirm ({ [pk] = "official" | "strategist" | "mstats" }),
---only for an agent half (DecksUI.choice_of gives no style for any other). Read by the box-deck fallback
---(Setup._replace_deck_if_asked) to tell the connector the deck it really plays. A session field, not saved.
Setup._decks_style = {}

---Does Confirm Seekers open the Decks screen (true) or run the old unpack at once (false)?
---@return boolean
function Setup.decks_screen_wanted()
    if not rawget(_G, "DecksUI") then
        return false
    end
    local mode = rawget(_G, "EngineMode")
    if type(mode) == "table" and mode.enabled == false then
        return false
    end
    if rawget(_G, "Lesson") and Lesson.on then
        return false
    end
    if rawget(_G, "Tutorial") and Tutorial.on then
        return false
    end
    if seeker_selection.red == "none" or seeker_selection.blue == "none" then
        return false
    end
    return true
end

---S382 (owner, 2026-12-28): the SELECT YOUR SEEKERS panel's confirm button names what comes next: "NEXT: DECKS"
---when confirming opens the Decks screen (Setup.decks_screen_wanted), else "START GAME" (the engine switched off, a
---lesson, the tutorial, a seat on the Deck Importer).
Setup.SEEKER_CONFIRM_DECKS = "NEXT: DECKS"
Setup.SEEKER_CONFIRM_START = "START GAME"

---@return string
function Setup.seeker_confirm_label()
    local ok, wanted = pcall(Setup.decks_screen_wanted)
    return (ok and wanted) and Setup.SEEKER_CONFIRM_DECKS or Setup.SEEKER_CONFIRM_START
end

---Write the confirm button's label (the panel's opening, every pick and take-back). Never throws.
function Setup.paint_seeker_confirm()
    if UI and UI.setAttribute then
        pcall(UI.setAttribute, "seekerConfirm", "text", Setup.seeker_confirm_label())
    end
end

---Confirm Seekers in the new flow: bot seats get their Seeker as before, then the Decks screen opens.
---@return boolean opened
function Setup.open_decks()
    Setup._auto_pick_bot_seekers()
    local red_key, blue_key = seeker_selection.red, seeker_selection.blue
    if not (red_key and SEEKER_BY_KEY[red_key] and blue_key and SEEKER_BY_KEY[blue_key]) then
        printToAll("Pick a Seeker for both seats.", { 1, 0.7, 0.2 })
        return false
    end
    UI.setAttribute("seekerPanel", "active", "false")
    Setup.stop_seeker_art_retries()
    return DecksUI.open({ red = red_key, blue = blue_key })
end

---Lay out a non-box deck's models: the box's models are already in the tray; the units of `cards` the tray lacks
---are taken from the Miniature Pool (Setup.lay_out_imported_standees, which reads the seat's logical deck: given it
---for the synchronous scan, then put back). `on_done` fires once every take has answered.
---@param player_key string
---@param cards table { [name] = copies }
---@param on_done function|nil
function Setup._lay_out_source_models(player_key, cards, on_done)
    local p = State.players and State.players[player_key]
    if not p then
        if on_done then
            on_done()
        end
        return
    end
    -- (p.deck is put back below; while the setup scan has not run it is the empty table State.init made)
    local names = {}
    for name in pairs(cards or {}) do
        names[#names + 1] = name
    end
    table.sort(names)
    local list = {}
    for _, name in ipairs(names) do
        for _ = 1, cards[name] do
            list[#list + 1] = name
        end
    end
    local called = false
    local function once()
        if called then
            return
        end
        called = true
        if on_done then
            on_done()
        end
    end
    local was = p.deck
    p.deck = list
    local ok = pcall(Setup.lay_out_imported_standees, player_key, once)
    p.deck = was
    if not ok then
        once()
    end
end

---The Decks screen's confirm: record each seat's deck source, unpack both boxes as Confirm Seekers did, build the
---chosen list in place of a box's deck, lay out the models, then raise setup_ready. The HUD, PLAY AGAIN and the
---Deck Importer stay down (Setup.reveal_board shows the first two at Start).
---@param choices table { red = { seeker, kind, name, cards, faces }, blue = { ... } } (DecksUI.choice_of)
---@return boolean ok
---@return string|nil why
function Setup.confirm_decks(choices)
    choices = type(choices) == "table" and choices or {}
    local seats = {
        { side = "red", color = "Red", pk = "player1" },
        { side = "blue", color = "Blue", pk = "player2" },
    }
    for _, seat in ipairs(seats) do
        local c = choices[seat.side]
        if type(c) ~= "table" or not SEEKER_BY_KEY[c.seeker] then
            return false, "no Seeker for " .. seat.color
        end
    end
    -- a custom deck may have switched the seat's Seeker
    Setup._decks_style = {}
    for _, seat in ipairs(seats) do
        local c = choices[seat.side]
        if seeker_selection[seat.side] ~= c.seeker then
            Setup.select_seeker(seat.side, c.seeker)
        end
        -- (S394: "ranked", a top-ranked list (S407: the Deck Workshop's counter, or an older caller), and S407:
        -- "malelab", the Male Lab pick, are built as a community list is)
        local kind = (c.kind == "community" or c.kind == "ranked" or c.kind == "malelab" or c.kind == "custom")
                and c.kind
            or "official"
        local cards = (DeckBuild and DeckBuild.copy_cards) and DeckBuild.copy_cards(c.cards) or c.cards
        seat.cards = cards
        if type(c.style) == "string" then
            Setup._decks_style[seat.pk] = c.style
        end
        -- (`in_place` is set once the seat's unpack, build and models are done: _seat_done below. A save taken
        -- before that says so after the reload, Setup.check_decks_after_reload.)
        -- A custom list is private: State.players ships to the agent's mirror (lua/agent_snapshot.lua redacts only
        -- hand, deck and bid_card), so its cards are not recorded here; the unpack gets them from `seat.cards`.
        State.players[seat.pk].deck_source = {
            kind = kind,
            name = tostring(c.name or (kind == "official" and "Official" or kind)),
            seeker = c.seeker,
            cards = (kind ~= "custom") and cards or nil,
        }
    end

    State.setup_started = true
    State.decks_stage = "loading"
    -- loaded now, shown by Start: the HUD's values (the panel stays hidden) and the pile labels (world objects the
    -- Decks panel covers)
    if UI_Engine and UI_Engine.update then
        pcall(UI_Engine.update)
    end
    if Bridge and Bridge.spawn_pile_labels then
        Bridge.spawn_pile_labels()
    end

    local same_game = State.epoch_gate()
    local loading_id = nil
    if Loading and Loading.begin then
        loading_id = Loading.begin("decks", { "Red", "Blue" }, "decks")
    end
    local function _progress(color)
        return function(fraction)
            if Loading and Loading.set_part then
                -- the models' top-up is the last tenth of a seat's bar
                Loading.set_part(loading_id, color, 0.9 * fraction)
            end
        end
    end
    local pending = #seats
    -- One setup_ready per confirm: the loading's end raises it, or (when a seat never answered) the failsafe below
    -- does; whichever comes second raises nothing, so a late unpack never re-raises Start in a started game.
    local raised = false
    local function _raise_setup_ready()
        raised = true
        State.set_pending_decision({
            type = "setup_ready",
            -- a human's whenever there is one: no bot or agent reveals the board for a human (owner, 2026-12-27)
            player_key = Setup.ready_owner(),
            context = {},
            callback = function()
                Setup.commit_start_game()
            end,
        })
    end
    local function _raise()
        if Loading and Loading.finish then
            Loading.finish(loading_id)
        end
        if not same_game() or raised then
            return
        end
        _raise_setup_ready()
        if DecksUI and DecksUI.show_start then
            DecksUI.show_start()
        end
    end
    local function _seat_done(color)
        if not same_game() then
            return
        end
        if Loading and Loading.set_part then
            Loading.set_part(loading_id, color, 1)
        end
        local src = State.players[(color == "Red") and "player1" or "player2"].deck_source
        if src then
            src.in_place = true
        end
        pending = pending - 1
        if pending == 0 then
            -- S423: after the game has loaded the pictures and models just spawned (a failsafe that fires during
            -- that wait raises instead, and the wait then runs nothing)
            if Loading and Loading.when_assets_ready then
                Loading.when_assets_ready(loading_id, _raise)
            else
                _raise()
            end
        end
    end

    for _, seat in ipairs(seats) do
        local c = choices[seat.side]
        local src = State.players[seat.pk].deck_source
        local name = SEEKER_BY_KEY[c.seeker].name
        printToAll(seat.color .. ": unpacking " .. name .. "...", { 0.85, 0.85, 0.85 })
        local opts = nil
        if src.kind ~= "official" then
            opts = { cards = seat.cards, faces = c.faces }
        end
        local ok, err = pcall(Setup.unpack_deck_box, SEEKER_BY_KEY[c.seeker].guid, seat.color, function()
            if not same_game() then
                return
            end
            printToAll(seat.color .. ": " .. name .. " ready!", { 0.2, 1, 0.2 })
            -- (a list that could not be built fell back to the box: Setup._replace_deck_if_asked)
            local now = State.players[seat.pk].deck_source
            if now and now.kind ~= "official" then
                Setup._lay_out_source_models(seat.pk, seat.cards, function()
                    _seat_done(seat.color)
                end)
            else
                _seat_done(seat.color)
            end
        end, _progress(seat.color), opts)
        if not ok then
            if Loading and Loading.finish then
                Loading.finish(loading_id)
            end
            error(err, 0)
        end
    end

    if Loading and Loading.arm_failsafe then
        Loading.arm_failsafe(loading_id, nil, function()
            Setup._decks_load_timed_out(same_game, _raise_setup_ready)
        end)
    end
    return true, nil
end

---The Decks loading ran out of time (Loading's failsafe; a seat's unpack or deck build never called back): the
---Decks panel goes and the board shows (DecksUI.on_load_timeout), and setup_ready is raised for the HUD's Start the
---Game so the game has a way on (it used to have nothing to answer). The chat says what to check first. Skipped for
---a new game since the confirm. (It never meets a raised setup_ready: the loading's end finishes the Loading
---session before it raises, and a finished session's failsafe does not fire.)
---@param same_game function State.epoch_gate()'s check
---@param raise function raises this confirm's setup_ready
function Setup._decks_load_timed_out(same_game, raise)
    -- N2: the Decks screen's failsafe line (DecksUI.TIMEOUT_WAY_ON) is the one chat line; this one only without it
    local decks_said = false
    if DecksUI and DecksUI.on_load_timeout then
        decks_said = pcall(DecksUI.on_load_timeout)
    end
    if not same_game() then
        return
    end
    if not decks_said then
        printToAll(
            "[Setup] A deck took too long to set up. Check that each player's deck and models are on the table, "
                .. "then press Start the Game.",
            { 1, 0.7, 0.3 }
        )
    end
    raise()
end

---A reload between the Decks confirm and Start (main.lua's restore): the seats whose unpack, deck build and models
---had not all finished when the save was taken (their deck_source has no `in_place`). Nothing re-runs a cut build
---(the table holds whatever it reached); each such seat is marked `in_place = false`, so Setup.commit_start_game
---lays its models out from the deck its scan reads, and the chat names the seat and says to check its deck and
---models before Start.
---@return string[] colours "Red" / "Blue" of the unfinished seats
function Setup.check_decks_after_reload()
    local out = {}
    if State.decks_stage ~= "loading" then
        return out
    end
    for _, seat in ipairs({ { "player1", "Red" }, { "player2", "Blue" } }) do
        local p = State.players and State.players[seat[1]]
        local src = p and p.deck_source
        if type(src) == "table" and src.in_place ~= true then
            src.in_place = false
            out[#out + 1] = seat[2]
        end
    end
    for _, color in ipairs(out) do
        local line = "[Setup] "
            .. color
            .. "'s deck was still being set up when the game was saved: check "
            .. color
            .. "'s deck and models on the table before Start (the deck on the table is the one played)."
        printToAll(line, { 1, 0.7, 0.3 })
        if broadcastToAll then
            broadcastToAll(color .. "'s deck was not finished when the game was saved: check it before Start.", {
                1,
                0.7,
                0.3,
            })
        end
    end
    return out
end

---Start of the Decks flow's game (the setup_ready answer, through Setup.commit_start_game): the Decks panel goes,
---the HUD and PLAY AGAIN show. Only while the Decks flow is between its confirm and Start (State.decks_stage ==
---"loading"); a no-op (false) otherwise, so the old flow and a retried start are untouched.
---@return boolean revealed
function Setup.reveal_board()
    if State.decks_stage ~= "loading" then
        return false
    end
    State.decks_stage = "done"
    if DecksUI and DecksUI.close then
        DecksUI.close()
    end
    if UI_Engine then
        UI_Engine.show()
        UI_Engine.update()
    end
    UI.setAttribute("playAgainPanel", "active", "true")
    return true
end

-- ============================================================
-- Seeker selection callbacks (generated from SEEKER_LIST)
-- ============================================================

for _, seeker in ipairs(SEEKER_LIST) do
    _G["onSeekerRed_" .. seeker.key] = function()
        Setup.select_seeker("red", seeker.key)
    end
    _G["onSeekerBlue_" .. seeker.key] = function()
        Setup.select_seeker("blue", seeker.key)
    end
end

_G["onSeekerRed_none"] = function()
    Setup.select_seeker("red", "none")
end

_G["onSeekerBlue_none"] = function()
    Setup.select_seeker("blue", "none")
end

function onSeekerCardHover(_, _, id)
    Setup.hover_seeker_card(id, true)
end

function onSeekerCardHoverEnd(_, _, id)
    Setup.hover_seeker_card(id, false)
end

function onSeekerHover(_, _, id)
    Setup.hover_seeker(id, true)
end

function onSeekerHoverEnd(_, _, id)
    Setup.hover_seeker(id, false)
end

function onConfirmSeekers()
    if Setup.decks_screen_wanted() then
        Setup.open_decks()
    else
        Setup.confirm_seeker_selection()
    end
end

-- ============================================================
-- Deployment zone button callbacks (TTS globals, one per zone)
-- ============================================================

---Route a zone-corner click. If a setup-bid `deployment_zone_choice` decision
---is currently pending for the clicker's player key, resolve it via the
---engine's decision pipeline so the setup flow advances. Otherwise fall
---through to the legacy standalone helper.
---@param zone_id integer 1-4
---@param player_color string "Red"|"Blue"
local function _route_deployment_zone_click(zone_id, player_color)
    -- S244: in a lesson only the corner the step points at may be clicked.
    if rawget(_G, "Lesson") and Lesson.on and Lesson.refuse("zone_pick", { zone = zone_id }) then
        return
    end
    -- Seat gate before either branch. Folding a non-seat colour into a player
    -- key let a White click ANSWER the decision that belonged to Blue (the old
    -- `not-Red -> player2` read), and on the fall-through path record as Red.
    local clicker_pk = _player_key_for_color(player_color)
    if not clicker_pk then
        printToAll(
            tostring(player_color) .. " is not a player seat -- only Red and Blue choose deployment zones.",
            { r = 1, g = 0.8, b = 0.4 }
        )
        return
    end
    local d = State and State.pending_decision
    if d and d.type == "deployment_zone_choice" then
        if d.player_key == clicker_pk then
            local battlefield = getObjectFromGUID(Config.GUIDS.battlefield)
            if battlefield then
                battlefield.clearButtons()
                if create_battlefield_debug_buttons then
                    create_battlefield_debug_buttons()
                end
            end
            if UI_Decision and UI_Decision.resolve then
                UI_Decision.resolve(zone_id)
            else
                State.resolve_decision(zone_id)
            end
            return
        end
        printToAll("Not your turn to choose a deployment zone.", { 1, 0.8, 0.4 })
        return
    end
    Setup.choose_deployment_zone(zone_id, player_color)
end

function onChooseDeploymentZone_1(_, player_color)
    _route_deployment_zone_click(1, player_color)
end

function onChooseDeploymentZone_2(_, player_color)
    _route_deployment_zone_click(2, player_color)
end

function onChooseDeploymentZone_3(_, player_color)
    _route_deployment_zone_click(3, player_color)
end

function onChooseDeploymentZone_4(_, player_color)
    _route_deployment_zone_click(4, player_color)
end
