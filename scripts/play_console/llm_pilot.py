"""Let a local Ollama model pilot one seat of a play-console game against the built-in Normal bot (key `hard`).

    python scripts/play_console/llm_pilot.py --game q01 --p1 polinore:hard --p2 auric:hard --me player1 --seed 7107

The game runs from a snapshot of the tree (``--snap``, default scripts/cache/local_llm_games/_snap) through the
console's own file protocol (server.py + numbered cmd/ chunks, out/ replies), so the console writes the same records
as for the agent pilots (decisions.jsonl and decisions/game_0.jsonl, pilot name ``--pilot``). Everything the model saw
and said goes to <out>/llm_log.jsonl; the game summary to <out>/summary.json. See docs/dev/play_console.md.
"""

import argparse
import json
import random
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
CACHE = REPO / "scripts" / "cache" / "local_llm_games"

RULES = """\
You are playing Malediction, a 2-player miniatures + card game, as one seat against a strong bot.
Board 30x30 inches, x and z from -15 to 15. Distances are in inches.

How to win: the game ends at the end of a round when a player has 40+ mastery; most mastery wins.
- Claiming a relic: at the end of each round, a unit within 1 inch of a husk (H on the map), not engaged, with no enemy
  within 1 inch of that husk and no relic yet, claims it: +10 mastery. Husks are the main source of mastery.
- Defeating an enemy unit gives you mastery equal to its echo cost. A relic carrier that dies costs its owner 10
  mastery and drops a new husk where it died.
- Units within 1 inch of an enemy are engaged. Moving away from, or shooting while engaged with, an enemy lets it
  retaliate (a free melee hit). A charge moves up to 2x speed and attacks; an attack needs range (rng 0 = melee).
- Each unit activates once per round with 2 AP: move, attack, charge, skills, spells cost AP. Ending early is allowed.
- Echo pays for deploying units and casting cards. Running out of deck loses the game.
- Stats in the unit lines: hp now/max, spd (inches per move), acc, def, pow graze/hit, rng. EXH = already activated,
  ENG = engaged. Map: '#' tall terrain (blocks movement and sight), '+' short, 'h' Hazardous (damage), 'b'
  Boosting, 'a' Arcane, 'H' husk, letters = units (your units and the enemy's are listed with positions).
"""

LESSONS = """\
Lessons from earlier players:
- Fliers with speed 8 reach a husk 16" away in one activation: count TWO moves of every enemy unit before you leave a
  husk or a wounded relic carrier in the open.
- Never charge alone into a unit that survives it. Count the retaliation and what can reach your unit afterwards.
- A relic carrier is worth 10 to the enemy when it dies. Keep it behind your line and out of two-move reach.
- Arrive together: move the group so that two or three units can strike in the same round.
- The bot feeds units one at a time and blocks husk claims with cheap units: kill what it sends, do not chase.
- Initiative bids: losing a bid loses the card. Bid only when going first this round wins something concrete.
- Every unit must activate each round. A unit standing in Hazardous terrain takes damage at its activation start.
- Mastery wins the game. Each round ask: which husk can I claim or deny, which kill is worth the most, what do I risk.
"""

FORMAT = """\
How to answer: each turn you get the events since your last answer, the state, the decision and a numbered list of
options. The numbers are in random order (not a ranking). Reply with JSON only:
{"reasoning": "<at most 3 short sentences about the position>", "answer": "<answer>"}
where <answer> is one of:
- an option number from the list, e.g. "4"
- only when the decision is action_choose_action: "MOVE x z" to move the active unit to a point of your own
  (e.g. "MOVE 4.5 -3.25"; refused if out of reach, blocked, or through Hazardous; "MOVE! x z" accepts Hazardous),
  or "SPELL <card name>" to cast a spell card from your hand that the list does not offer.
"""

LUA_STATE = r"""
show(true) map()
p('-- card notes (your hand)')
for _, c in ipairs(State.players[C.me].hand or {}) do
  local n = type(c) == 'table' and (c.name or c.card_name) or c
  local db = CARD_DB[n] or {}
  if db.ability_text then p(n .. ' [' .. tostring(db.card_type) .. ', echo ' .. tostring(db.echo_cost) .. ']: '
    .. db.ability_text)
  elseif db.stats then local s = db.stats; local k = {}
    for _, x in ipairs(db.skills or {}) do k[#k + 1] = x.name end
    p(n .. ' [unit, echo ' .. tostring(db.echo_cost) .. '] hp' .. tostring(s.health) .. ' spd' .. tostring(s.speed)
      .. ' rng' .. tostring(s.range) .. ' pow' .. tostring(s.power_graze) .. '/' .. tostring(s.power_hit)
      .. ' skills ' .. table.concat(k, ', '))
  end
end
p('-- skills on the board')
local seen = {}
for _, u in pairs(State.units or {}) do
  local db = CARD_DB[u.card_name or u.name] or {}
  for _, s in ipairs(db.skills or {}) do
    if not seen[s.name] then seen[s.name] = true
      local sd = SKILL_DB[s.name]
      local t = sd and sd.levels and (sd.levels[s.level or 1] or sd.levels[1])
      if t then p(s.name .. ': ' .. tostring(t):sub(1, 150)) end
    end
  end
end
"""


class Console:
    """The console's file protocol (as scripts/play_console/c.py)."""

    def __init__(self, d: Path, timeout: float = 1200.0):
        self.d, self.timeout = d, timeout

    def send(self, code: str) -> str:
        """Drop one chunk into cmd/ and wait for its reply."""
        nums = [int(f.stem) for f in (self.d / "cmd").glob("*.lua")]
        n = max(nums, default=0) + 1
        tmp = self.d / "cmd" / f"{n}.tmp"
        tmp.write_text(code, encoding="utf-8")
        tmp.rename(self.d / "cmd" / f"{n}.lua")
        out = self.d / "out" / f"{n}.txt"
        t0 = time.time()
        while not out.exists():
            if (self.d / "dead").exists():
                raise RuntimeError("SERVER DEAD " + (self.d / "lua_err.txt").read_text(errors="replace")[-2000:])
            if time.time() - t0 > self.timeout:
                raise TimeoutError(f"console chunk {n} timed out")
            time.sleep(0.05)
        time.sleep(0.02)
        return out.read_text(encoding="utf-8", errors="replace")


def parse_pending(text: str):
    """The last PENDING block of a reply: (type, unit, ctx, [(index, line)])."""
    lines = text.splitlines()
    start = None
    for i, ln in enumerate(lines):
        if ln.startswith("PENDING decision:"):
            start = i
    if start is None:
        return None
    m = re.match(r"PENDING decision: (\S+) unit=(\S+) ctx=(.*)", lines[start])
    opts = []
    for ln in lines[start + 1 :]:
        mo = re.match(r"  \[(\d+)\] (.*)", ln)
        if mo:
            opts.append((int(mo.group(1)), mo.group(2)))
        elif ln.startswith("  .. ") or ln.startswith("  options="):
            continue
        else:
            break
    if not m:
        return ("?", "nil", "", opts)
    return (m.group(1), m.group(2), m.group(3), opts)


def value_key(line: str) -> str:
    """The value part of an option line: its trailing {...} table, else its last word."""
    if line.endswith("}") and "{" in line:
        return line[line.index("{") :]
    return line.split()[-1] if line.split() else line


def dedupe(opts):
    """Drop the console's 'generic X' rows that repeat another row's value."""
    keys = [value_key(t) for _, t in opts]
    keep = []
    for (i, t), k in zip(opts, keys, strict=True):
        dup = t.startswith("generic ") and sum(1 for (_, t2), k2 in zip(opts, keys, strict=True) if k2 == k and t2 != t)
        if not dup:
            keep.append((i, t))
    return keep or opts


def first_index(opts) -> dict:
    """Option text -> its first console index."""
    out: dict = {}
    for i, t in opts:
        out.setdefault(t, i)
    return out


def action_kind(line: str) -> str:
    """A coarse kind of an option line or a free answer."""
    m = re.search(r"action=(\w+)", line)
    if m:
        return m.group(1)
    if "end activation" in line or line.endswith(" end"):
        return "end"
    return line.split()[0] if line.split() else "?"


def ollama(url, model, messages, num_ctx, timeout):
    """One /api/chat call (JSON-schema output); returns the response dict."""
    body = {
        "model": model,
        "messages": messages,
        "stream": False,
        "keep_alive": "60m",
        "format": {
            "type": "object",
            "properties": {"reasoning": {"type": "string"}, "answer": {"type": "string"}},
            "required": ["reasoning", "answer"],
        },
        "options": {"temperature": 0.2, "num_ctx": num_ctx, "num_predict": 320, "seed": 1},
    }
    req = urllib.request.Request(
        url + "/api/chat", data=json.dumps(body).encode(), headers={"Content-Type": "application/json"}
    )
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read())


def parse_answer(content: str, n_opts: int, menu: bool):
    """(command kind, payload, error). kinds: pick / move / spell."""
    try:
        js = json.loads(content)
        ans = str(js.get("answer", "")).strip()
        reasoning = str(js.get("reasoning", ""))
    except (json.JSONDecodeError, AttributeError):
        m = re.search(r'"answer"\s*:\s*"([^"]*)"', content or "")
        ans, reasoning = (m.group(1) if m else ""), content
    ans = ans.strip().strip(".").strip()
    m = re.fullmatch(r"(?:option\s*)?\[?(\d+)\]?", ans, re.I)
    if m:
        k = int(m.group(1))
        if 1 <= k <= n_opts:
            return reasoning, ans, ("pick", k), None
        return reasoning, ans, None, f"option {k} is not in the list (1..{n_opts})"
    m = re.fullmatch(r"MOVE(!?)\s+(-?\d+(?:\.\d+)?)[ ,]+(-?\d+(?:\.\d+)?)", ans, re.I)
    if m:
        if not menu:
            return reasoning, ans, None, "MOVE is only allowed at action_choose_action"
        return reasoning, ans, ("move", (float(m.group(2)), float(m.group(3)), m.group(1) == "!")), None
    m = re.fullmatch(r"SPELL\s+(.+)", ans, re.I)
    if m:
        if not menu:
            return reasoning, ans, None, "SPELL is only allowed at action_choose_action"
        return reasoning, ans, ("spell", m.group(1).strip()), None
    return reasoning, ans, None, f"cannot read the answer {ans!r}: give an option number, MOVE x z or SPELL name"


def lua_str(s: str) -> str:
    """A Lua long-bracket string."""
    return "[==[" + s + "]==]"


def deliver(con: Console, cmd, ty: str):
    """Send one answer; returns (reply, refusal message or None)."""
    kind, val = cmd
    if kind == "pick":
        reply = con.send(f"pick({val})")
        return reply, engine_refusal(reply, ty)
    if kind == "move":
        x, z, force = val
        reply = con.send(f"mv({x}, {z}{', true' if force else ''})")
        if "-- refused this chunk:" in reply or "INVALID move" in reply or "HAZARD move" in reply:
            msg = [ln.strip() for ln in reply.splitlines() if "INVALID move" in ln or "HAZARD move" in ln]
            return reply, (msg[0] if msg else "move refused")
        return reply, None
    reply = con.send(f"send({{action='spell', card_name={lua_str(val)}}})")
    if "NOT SENT" in reply:
        return reply, "spell not sent: the console allows only listed answer shapes now"
    return reply, engine_refusal(reply, ty)


def engine_refusal(reply: str, ty: str):
    """The engine's re-prompt line for this decision type in a reply, if any."""
    for ln in reply.splitlines():
        if f"[decision] {ty}:" in ln and ("re-prompting" in ln or "giving up" in ln):
            return "refused by the engine: " + ln.strip(" |")
    return None


def fallback_index(index_of: dict, banned: set):
    """The safe default: an 'end' / 'done' / 'decline' option if offered, else the first not refused."""
    free = [(t, i) for t, i in sorted(index_of.items(), key=lambda x: x[1]) if t not in banned]
    for t, i in free:
        if t.startswith(("end activation", "done", "decline", "pass")):
            return i
    return free[0][1] if free else None


def events_of(reply: str, keep: int = 40) -> str:
    """The chat lines of a reply, last `keep`."""
    ev = [ln for ln in reply.splitlines() if ln.startswith("  |")]
    if len(ev) > keep:
        ev = [f"  | ... {len(ev) - keep} earlier lines cut"] + ev[-keep:]
    return "\n".join(ev) if ev else "(none)"


def start_server(snap: Path, d: Path, a) -> subprocess.Popen:
    """Start the snapshot's console server for this game directory."""
    args = [f"p1={a.p1}", f"p2={a.p2}", f"me={a.me}", f"seed={a.seed}", f"pilot={a.pilot}"]
    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    return subprocess.Popen(
        [sys.executable, str(snap / "scripts" / "play_console" / "server.py"), str(d), *args],
        cwd=str(snap),
        creationflags=flags,
    )


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--game", required=True)
    ap.add_argument("--p1", required=True)
    ap.add_argument("--p2", required=True)
    ap.add_argument("--me", default="player1")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--model", default="qwen2.5:7b-instruct-q4_K_M")
    ap.add_argument("--pilot", default="qwen2.5-7b")
    ap.add_argument("--url", default="http://127.0.0.1:11434")
    ap.add_argument("--num-ctx", type=int, default=16384)
    ap.add_argument("--timeout", type=float, default=180.0, help="seconds per model call")
    ap.add_argument("--memory", type=int, default=6, help="past exchanges kept in the prompt")
    ap.add_argument("--max-decisions", type=int, default=600)
    ap.add_argument("--snap", default=str(CACHE / "_snap"))
    a = ap.parse_args()

    d = CACHE / a.pilot / a.game
    if d.exists() and any(d.iterdir()):
        sys.exit(f"{d} is not empty; pick another --game")
    d.mkdir(parents=True, exist_ok=True)
    system = RULES + "\n" + LESSONS + "\n" + FORMAT
    (d / "system_prompt.txt").write_text(system, encoding="utf-8")
    (d / "args.json").write_text(json.dumps(vars(a), indent=1), encoding="utf-8")
    log = open(d / "llm_log.jsonl", "a", encoding="utf-8")  # noqa: SIM115 (held for the whole game)
    srv = start_server(Path(a.snap), d, a)
    for _ in range(200):
        if (d / "cmd").exists() and (d / "out").exists():
            break
        time.sleep(0.05)
    con = Console(d)
    rng = random.Random(a.seed)
    memory: list[str] = []
    stats = {"decisions": 0, "forced": 0, "model": 0, "valid_first": 0, "retried_ok": 0, "fallback": 0,
             "model_seconds": 0.0, "prompt_tokens": [], "kinds": {}, "bot_rank1": 0}  # fmt: skip
    t_game = time.time()
    result_line = None
    reply = con.send("go()")
    idle = 0
    banned: set[str] = set()  # option texts the engine refused for the pending decision
    try:
        while stats["decisions"] < a.max_decisions:
            if "GAME OVER" in reply or "game over:" in reply:
                result_line = next(ln for ln in reply.splitlines() if "GAME OVER" in ln or "game over:" in ln)
                break
            pend = parse_pending(reply)
            if not pend or not pend[3]:
                idle += 1
                if idle > 5:
                    result_line = "STUCK: no pending decision and no result"
                    break
                reply = con.send("go()")
                continue
            idle = 0
            ty, unit, ctx, raw_opts = pend
            opts = [o for o in dedupe(raw_opts) if o[1] not in banned]
            if not opts:
                result_line = "STUCK: the engine refused every listed option"
                break
            n = stats["decisions"] = stats["decisions"] + 1
            row = {"n": n, "type": ty, "unit": unit, "ctx": ctx, "console_options": raw_opts, "t": time.time()}
            events = events_of(reply)
            if len(opts) == 1:
                stats["forced"] += 1
                cmd = ("pick", opts[0][0])
                reply, refusal = deliver(con, cmd, ty)
                if refusal:
                    banned.add(opts[0][1])
                    stats["engine_refused"] = stats.get("engine_refused", 0) + 1
                else:
                    banned.clear()
                row.update(status="forced", sent=opts[0][1], console_index=opts[0][0], refused=refusal)
                log.write(json.dumps(row) + "\n")
                log.flush()
                memory.append(f"#{n} {ty}: only option {opts[0][1][:90]}")
                memory[:] = memory[-a.memory :]
                continue
            state = con.send(LUA_STATE)
            order = list(range(len(opts)))
            rng.shuffle(order)
            shown = [opts[j] for j in order]  # shown number k -> opts[order[k-1]]
            listing = "\n".join(f"  {k}) {t}" for k, (_, t) in enumerate(shown, 1))
            menu = ty == "action_choose_action"
            user = (
                "Your recent answers:\n" + ("\n".join(memory) or "(none)")
                + "\n\nEvents since your last answer:\n" + events
                + "\n\nState:\n" + state.strip()
                + f"\n\nDECISION: {ty} unit={unit} ctx={ctx}\nOPTIONS:\n{listing}\n"
                + ("You may also answer MOVE x z or SPELL <card name>.\n" if menu else "")
                + "Answer with the JSON object."
            )  # fmt: skip
            messages = [{"role": "system", "content": system}, {"role": "user", "content": user}]
            attempts = []
            cmd = None
            status = None
            index_of = first_index(raw_opts)
            for attempt in range(2):
                t0 = time.time()
                try:
                    resp = ollama(a.url, a.model, messages, a.num_ctx, a.timeout)
                    content = resp.get("message", {}).get("content", "")
                    err_call = None
                except (urllib.error.URLError, TimeoutError, OSError, ValueError) as e:
                    resp, content, err_call = {}, "", f"model call failed: {e}"
                dt = time.time() - t0
                stats["model_seconds"] += dt
                stats["model"] += 1
                stats["prompt_tokens"].append(resp.get("prompt_eval_count"))
                if err_call:
                    reasoning, ans, parsed, err = "", "", None, err_call
                else:
                    reasoning, ans, parsed, err = parse_answer(content, len(shown), menu)
                att = {"attempt": attempt, "seconds": round(dt, 2), "prompt_tokens": resp.get("prompt_eval_count"),
                       "eval_tokens": resp.get("eval_count"), "raw": content, "reasoning": reasoning, "answer": ans,
                       "parse_error": err}  # fmt: skip
                if parsed and parsed[0] == "pick":
                    idx = index_of.get(shown[parsed[1] - 1][1])
                    if shown[parsed[1] - 1][1] in banned:
                        parsed, err = None, f"option {parsed[1]} was already refused by the engine"
                    elif idx is None:
                        parsed, err = None, "that option is no longer offered"
                    else:
                        parsed = ("pick", idx)
                if parsed:
                    cmd = parsed
                    reply, refusal = deliver(con, cmd, ty)
                    att["sent"] = cmd
                    if refusal:
                        att["refused"] = refusal
                        err = refusal
                        cmd = None
                        if parsed[0] != "move":
                            # the engine re-prompted: the console re-listed the answers
                            stats["engine_refused"] = stats.get("engine_refused", 0) + 1
                            if parsed[0] == "pick":
                                banned.add(next(t for t, i in index_of.items() if i == parsed[1]))
                            pend2 = parse_pending(reply)
                            if not pend2 or pend2[0] != ty or not pend2[3]:
                                attempts.append(att)
                                status = "refused_moved_on"
                                break
                            index_of = first_index(pend2[3])
                    else:
                        attempts.append(att)
                        status = "valid_first" if attempt == 0 else "retried_ok"
                        break
                attempts.append(att)
                messages = messages + [
                    {"role": "assistant", "content": content or "(no answer)"},
                    {
                        "role": "user",
                        "content": f"That answer was not accepted: {err}. Answer again with the JSON "
                        "object, using an option number from the list.",
                    },  # fmt: skip
                ]
            if status is None:
                status = "fallback"
                fb = fallback_index(index_of, banned)
                cmd = ("pick", fb) if fb is not None else None
                if cmd:
                    reply, refusal = deliver(con, cmd, ty)
                    if refusal:
                        stats["engine_refused"] = stats.get("engine_refused", 0) + 1
                        banned.add(next(t for t, i in index_of.items() if i == fb))
                        attempts.append({"fallback_refused": refusal})
            if status in ("valid_first", "retried_ok") or (
                status == "fallback" and not (attempts and "fallback_refused" in attempts[-1])
            ):
                banned.clear()
            stats[status if status != "refused_moved_on" else "fallback"] += 1
            sent_line = next((t for t, i in index_of.items() if cmd and cmd[0] == "pick" and i == cmd[1]), None)
            if cmd and cmd[0] == "pick":
                kind = action_kind(sent_line or "")
                if cmd[1] == 1:
                    stats["bot_rank1"] += 1
            elif cmd:
                kind = cmd[0]
                sent_line = f"{cmd[0]} {cmd[1]}"
            else:
                kind = "?"
            if menu:
                stats["kinds"][kind] = stats["kinds"].get(kind, 0) + 1
            last = attempts[-1] if attempts else {}
            row.update(status=status, prompt=user, shown_order=[opts[j][0] for j in order], attempts=attempts,
                       sent=sent_line, console_index=cmd[1] if cmd and cmd[0] == "pick" else None, kind=kind,
                       round_hint=re.search(r"== round (\S+)", state).group(1) if "== round" in state else None)  # fmt: skip
            log.write(json.dumps(row) + "\n")
            log.flush()
            memory.append(f"#{n} {ty}: chose {str(sent_line)[:90]} -- {str(last.get('reasoning', ''))[:160]}")
            memory[:] = memory[-a.memory :]
            pt = [x for x in stats["prompt_tokens"] if x]
            print(f"[{a.game}] #{n} {ty} {status} {kind} ({last.get('seconds')}s, {pt[-1] if pt else '?'} tok)",
                  flush=True)  # fmt: skip
    finally:
        pt = [x for x in stats["prompt_tokens"] if x]
        summary = dict(stats, prompt_tokens_mean=(sum(pt) / len(pt)) if pt else None,
                       prompt_tokens_max=max(pt) if pt else None, prompt_tokens=None,
                       game_seconds=round(time.time() - t_game, 1), result=result_line, args=vars(a))  # fmt: skip
        (d / "summary.json").write_text(json.dumps(summary, indent=1), encoding="utf-8")
        log.close()
        (d / "stop").write_text("")
        try:
            srv.wait(timeout=10)
        except subprocess.TimeoutExpired:
            srv.kill()
        print(json.dumps(summary, indent=1))


if __name__ == "__main__":
    main()
