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

You need Python 3.11+ and a checkout of this repository.

Optional but recommended: `pip install lupa` (or `uv sync --extra connector`). With it the connector builds the
AI's view of the board itself, so the game does not stall while the AI thinks.

Register the server with your Claude client as a local MCP server named `malediction`:

- **Claude Code:** `claude mcp add malediction -- python /path/to/repo/scripts/agent_bridge/mcp_server.py`
- **Claude desktop app:** add it as a local MCP server (Settings, Developer, Edit Config):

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
