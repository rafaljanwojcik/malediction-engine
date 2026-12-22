# Agent connector: how a player without Python could install it

Status: **exploration, 2026-11-22. Update 2026-12-05: an extension file (`.mcpb`) was built after all, without
an `.exe` and without a port: the "uv" server type (MCPB manifest 0.4) lets Claude Desktop install the Python
connector itself with its own uv (`packaging/mcpb/`, `scripts/build_mcpb.py`, the connector README's "Single-file
install"). Routes A and B below are superseded by it.**

## The question

Today the Hard opponent (Claude through the connector) needs Python on the player's PC: Claude starts `scripts/agent_bridge/mcp_server.py`
(stdio MCP, standard library only), and the mod talks to it on `127.0.0.1:8766`. The owner asked how a
non-technical player who only has the Claude Desktop app could play, and stated his preference:
nothing installed outside Claude Desktop, and no `.exe`.

Something has to run on the player's PC (or on a server), because Claude's chat cannot reach Tabletop
Simulator by itself. The routes differ in what that something is and how it gets there.

## Routes

| Route | Player's steps | In Anthropic's directory | Works in Claude Desktop chat | Cost to us |
|---|---|---|---|---|
| A. Extension file (`.mcpb`) with the bridge frozen into an `.exe` | Drag one file into Settings > Extensions, Install | No | Yes | Small: no rewrite. Windows only; an unsigned program may raise a Windows or antivirus warning. **The owner does not want an `.exe`.** |
| B. Extension file (`.mcpb`) with the bridge ported to JavaScript | Same as A | No | Yes | The port (below). Claude Desktop ships Node for extensions, so no program inside and macOS works too. **Best fit for the owner's preference.** |
| C. Plugin bundle with a local server | Customize > Plugins | Yes, after review | **No**: a plugin's local server is "Ignored" in chat; it loads only in Cowork and Claude Code | Python may stay (the checklist allows `uvx`, `uv run`, `pipx run`, or `node <file>`), but then the player needs Python. Whether the app supplies a runtime to a plugin's server is not stated. |
| D. Hosted connector (a server the owner runs) | Add from the directory, or paste one URL | Yes, after review | Yes, also web and mobile | The owner runs a server (cost, uptime, abuse). The mod would talk to that server instead of localhost. Any language. |

## Why no directory listing for routes A and B

Anthropic's publishing page says desktop extension listings are deprecated and the directory no longer
accepts local MCP servers packaged as desktop extensions. Local servers are to be shipped inside a
plugin bundle, and a plugin's local server does not run in the chat window. So a player gets an
extension file from us (Workshop page, GitHub release), and updates are manual: install a newer file.

One older help article still points to a submission form for desktop extensions. The newer pages were
taken as current. Not checked with Anthropic.

## What a listing needs (routes C and D)

- A paid Claude plan to submit (Free accounts cannot). Portal: `claude.ai/directory/manage`.
- Plugin: a public GitHub repository, a README (40 words or more), a licence, readable source, no bundled
  binaries or `.mcpb`. Automated validation and a security scan on every version; a person reviews a
  new listing. Files over 256 KiB are held for a reviewer: `core.py` is 413 KiB and would need splitting.
- Connector: a privacy policy, a documentation URL, a support contact, an icon, and every tool
  annotated (title, and read-only or destructive hint).
- Review time is not fixed. No fee is mentioned.

## Size and risk of the JavaScript port (route B)

- About 9,000 lines of Python: `core.py` (7,328), `http_adapter.py` (763), `session.py` (421),
  `mcp_server.py` (416). The engine and the mod are untouched.
- Main risk: small text differences (rounding, sort order, wording). The agent's play depends on the
  exact text. Test: replay the recorded games through both versions and require identical output.
- Second risk: two copies. The Python version also hosts the headless test games and has 861 tests.
  Either both stay in step, or the tests and the host are ported too.
- The install flow is untried. First step when this resumes: a tiny "hello" extension, installed once
  by a person in Claude Desktop, before any port.

## Open points

- Does installing an extension file work on the Free Claude plan? The docs do not say.
- Does Cowork supply a runtime to a plugin's local server? Not stated; never tried.
- The exact `.mcpb` manifest fields (MANIFEST.md in the MCPB repository) were not read.

## Sources (read 2026-11-22)

- https://claude.com/docs/directory/publish.md
- https://claude.com/docs/connectors/building/submission.md
- https://claude.com/docs/connectors/building/mcpb.md
- https://claude.com/docs/plugins/platform-support.md
- https://claude.com/docs/plugins/pre-submission-checklist.md
- https://claude.com/docs/connectors/custom/add-unlisted.md
- https://support.claude.com/en/articles/10949351-get-started-with-local-mcp-servers-on-claude-desktop

Related: [agent_bridge.md](agent_bridge.md).
