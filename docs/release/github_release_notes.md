# GitHub release notes (draft)

Title: **Malediction Hard opponent: installer for the Claude desktop app**

`malediction.mcpb` lets Claude play Blue against you in the Malediction + Rules Engine mod for Tabletop Simulator
(Steam Workshop item 3850136294). It is one file: no terminal, Python or git.

## Install

1. Download `malediction.mcpb` below.
2. Open it with the Claude desktop app:
   - **macOS:** double-click the file.
   - **Windows:** press Win+R, paste `claude-desktop.exe "%USERPROFILE%\Downloads\malediction.mcpb"` and press
     Enter. (Double-click does nothing on Windows: the Claude app registers no file type.)
3. Click **Install**. The first install downloads what it needs, so stay online for a minute or two.
4. Quit the Claude app completely and start it again.

## Play

1. In Tabletop Simulator load the mod, turn **Rules engine** on and pick **Clash vs Bot**, **Hard**.
2. In the Claude app ask: "Play Malediction with me in Tabletop Simulator". Claude writes a 6-digit code.
3. Type the code into the pairing panel in the game. Claude plays Blue; you play Red.

## Good to know

- It runs on your computer and reads the game's code from the Workshop mod.
- Claude sees only what a player in its seat could see: never your hand, the deck order or a face-down bid.
- After an update of the Workshop mod, install the newest file from this page the same way.
- Clash 1v1 only. The project is in development: report problems under Issues.
