# The Claude connector (experimental)

Lets an AI model play one seat of a Malediction game through its own chat window: the Hard opponent in the mod.

It is unofficial, it is not an Anthropic product, and it is the youngest part of this project. Expect rough edges.

## How it fits together

```
Claude app  <-- MCP (stdio) -->  mcp_server.py  <-- 127.0.0.1:8766 -->  the mod in Tabletop Simulator
```

- `mcp_server.py` is a small local program the Claude app starts. It uses the Python standard library only.
- The mod connects to it on your own machine. Nothing leaves your computer except what your chat app sends to its
  model, which is the text of the game as that seat sees it.
- The AI sees only what a player in its seat could see: never your hand, the deck order, a face-down bid or a
  secret choice.

## Setup

You need Python 3.11 or newer ([python.org](https://www.python.org/downloads/)) and a copy of this repository
(the green "Code" button on GitHub, "Download ZIP", unpacked anywhere; or a git clone). Then one command, in a
terminal opened in the repository's folder:

```
python scripts/agent_bridge/install.py
```

It registers the connector with the Claude desktop app, and with Claude Code when that is installed, and tells you
what it did. Then quit the Claude app completely and start it again.

- `python scripts/agent_bridge/install.py --check` shows what is set up and changes nothing.
- `python scripts/agent_bridge/install.py --uninstall` removes the connector again.
- `--with-lupa` also installs the optional `lupa` package (same as `pip install lupa` or
  `uv sync --extra connector`). With it the connector builds the AI's view of the board itself, so the game does
  not stall while the AI thinks.

What the installer changes: one entry named `malediction` in the desktop app's `claude_desktop_config.json`. Every
other entry is kept, and the file as it was is saved beside it as `claude_desktop_config.json.before-malediction`.
If you move or delete the repository folder later, run the installer again from the new place (or `--uninstall`).

<details>
<summary>Doing it by hand</summary>

- **Claude Code:** `claude mcp add --scope user malediction -- python /path/to/repo/scripts/agent_bridge/mcp_server.py`
- **Claude desktop app:** Settings, Developer, Edit Config, and add:

  ```json
  {
    "mcpServers": {
      "malediction": {
        "command": "python",
        "args": ["/path/to/repo/scripts/agent_bridge/mcp_server.py"]
      }
    }
  }
  ```

  Use the full path to your Python if `python` is not on the app's PATH. Restart the app afterwards.

</details>

## Playing

1. In Tabletop Simulator, load the mod, switch **Rules engine** on and click **Hard**.
2. In a new chat, ask Claude to play Malediction **with you in Tabletop Simulator**. (Without those words it may
   start a headless practice game against the built-in bot instead.) Say how you want it to play if you care:
   aggressive, careful, talkative, quiet.
3. Claude shows a 6-digit pairing code. Type it into the mod's pairing panel.
4. Pick the seekers and start the game. You are Red; the AI plays Blue.

## Other entry points

- `cli.py`: the same functions from a terminal (`serve`, `wait`, `act`, `state`, ...). `selftest_game.py` plays a
  whole headless game through it.
- `HANDBOOK.md` and `DECKS.md`: what the AI is given to read.
- `tests/`: `python -m unittest discover -s scripts/agent_bridge/tests -p "test_*.py"`.

Design and history: `docs/dev/agent_bridge.md`. Ways a player without Python could install it, none built yet:
`docs/dev/agent_distribution_options.md`.
