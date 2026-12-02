#!/usr/bin/env python3
"""TTS Test Bridge — TCP bridge for pushing Lua and running tests in Tabletop Simulator.

Uses the TTS External Editor Protocol (ports 39999/39998) to:
- Check connectivity to a running TTS instance
- Execute arbitrary Lua and capture results
- Push updated Global scripts via Save & Play
- Run named TestRunner tests and report structured JSON results

"""

import argparse
import contextlib
import json
import os
import socket
import sys
import threading
import time


class TTSBridge:
    """TCP client for the TTS External Editor Protocol."""

    TTS_PORT = 39999  # TTS listens here
    EDITOR_PORT = 39998  # We listen here for TTS responses

    def __init__(self):
        self._responses = []
        self._lock = threading.Lock()
        self._listener_sock = None
        self._listener_thread = None

    # ----------------------------------------------------------
    # Listener: receives messages from TTS on port 39998
    # ----------------------------------------------------------

    def _start_listener(self):
        """Bind port 39998 and accept TTS responses in a background thread."""
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            sock.bind(("0.0.0.0", self.EDITOR_PORT))
        except OSError as e:
            raise ConnectionError(
                f"Cannot bind to port {self.EDITOR_PORT}. "
                "Another application (Atom TTS plugin, VS Code extension) may be using it. "
                f"Close other TTS editor tools and retry. ({e})"
            ) from e
        sock.listen(5)
        sock.settimeout(1.0)  # So the accept loop can check for shutdown
        self._listener_sock = sock

        def accept_loop():
            while True:
                try:
                    conn, _ = sock.accept()
                    conn.settimeout(5.0)
                    data = b""
                    while True:
                        chunk = conn.recv(65536)
                        if not chunk:
                            break
                        data += chunk
                    conn.close()
                    if data:
                        try:
                            msg = json.loads(data.decode("utf-8"))
                            with self._lock:
                                self._responses.append(msg)
                        except json.JSONDecodeError:
                            pass  # Ignore malformed messages
                except TimeoutError:
                    continue
                except OSError:
                    break  # Socket closed, exit loop

        self._listener_thread = threading.Thread(target=accept_loop, daemon=True)
        self._listener_thread.start()

    def _stop_listener(self):
        """Close the listener socket."""
        if self._listener_sock:
            with contextlib.suppress(OSError):
                self._listener_sock.close()
            self._listener_sock = None

    # ----------------------------------------------------------
    # Send: messages to TTS on port 39999
    # ----------------------------------------------------------

    def _send(self, message, timeout=5.0):
        """Send a JSON message to TTS. Raises ConnectionError on failure."""
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.settimeout(timeout)
        try:
            sock.connect(("localhost", self.TTS_PORT))
            sock.sendall(json.dumps(message).encode("utf-8"))
        except (ConnectionRefusedError, TimeoutError, OSError) as e:
            raise ConnectionError(
                f"Could not connect to TTS on port {self.TTS_PORT}. "
                f"Ensure Tabletop Simulator is running with a save loaded. ({e})"
            ) from e
        finally:
            sock.close()

    # ----------------------------------------------------------
    # Wait for a specific response
    # ----------------------------------------------------------

    def _wait_for_response(self, filter_fn, timeout=15.0):
        """Poll responses until filter_fn(msg) returns True or timeout."""
        deadline = time.time() + timeout
        while time.time() < deadline:
            with self._lock:
                for i, msg in enumerate(self._responses):
                    if filter_fn(msg):
                        self._responses.pop(i)
                        return msg
            time.sleep(0.1)
        return None

    def _collect_errors(self):
        """Collect and remove any Lua error messages (messageID 3) from responses."""
        errors = []
        with self._lock:
            remaining = []
            for msg in self._responses:
                if msg.get("messageID") == 3:
                    errors.append(msg)
                else:
                    remaining.append(msg)
            self._responses = remaining
        return errors

    # ----------------------------------------------------------
    # High-level operations
    # ----------------------------------------------------------

    # Marker prefix for identifying bridge responses among print output.
    # TTS doesn't send messageID 5 (returnValue) for Execute Lua, so we
    # use print() with a unique prefix and listen for messageID 2 instead.
    MARKER = "__BRIDGE__"

    def check_connection(self, timeout=5.0):
        """Health check: TCP probe + minimal Lua execution.

        Returns (success: bool, result: dict).
        """
        # Step 1: TCP probe
        probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        probe.settimeout(timeout)
        try:
            probe.connect(("localhost", self.TTS_PORT))
            probe.close()
        except (ConnectionRefusedError, TimeoutError, OSError):
            return False, {
                "status": "failed",
                "error": (
                    f"Could not connect to TTS on port {self.TTS_PORT}. "
                    "Ensure Tabletop Simulator is running with a save loaded."
                ),
            }

        # Step 2: Execute minimal Lua via print-based protocol
        lua_code = (
            'print("' + self.MARKER + "health_check:"
            '" .. JSON.encode({status="connected", object_count=#getAllObjects()}))'
        )
        success, resp = self.execute_lua(lua_code, return_id="health_check", timeout=timeout)

        if not success:
            # Refine the error message for health check context
            err = resp.get("error", resp.get("message", "Unknown error"))
            return False, {
                "status": "failed",
                "error": (
                    "TCP connection to TTS succeeded but Lua execution failed. "
                    f"The save may not be fully loaded. ({err})"
                ),
            }

        # Parse the return value
        return_val = resp.get("returnValue", "")
        try:
            result = json.loads(return_val)
            return True, result
        except (json.JSONDecodeError, TypeError):
            return True, {"status": "connected", "raw": return_val}

    def execute_lua(self, script, return_id="default", timeout=15.0):
        """Execute Lua code in TTS Global context.

        Uses print() with a marker prefix since TTS doesn't send messageID 5
        return values. The script should NOT include its own print/return for
        the result — this method wraps it.

        Returns (success: bool, result: dict) where result has a 'returnValue' key.
        """
        try:
            self._start_listener()
        except ConnectionError as e:
            return False, {"error": str(e), "type": "connection_error"}

        marker_tag = f"{self.MARKER}{return_id}:"

        try:
            self._send(
                {
                    "messageID": 3,
                    "guid": "-1",
                    "script": script,
                }
            )

            resp = self._wait_for_response(
                lambda m: (
                    m.get("messageID") == 2
                    and isinstance(m.get("message", ""), str)
                    and m["message"].startswith(marker_tag)
                ),
                timeout=timeout,
            )

            if resp is None:
                # Check for Lua errors (messageID 3 from TTS)
                errors = self._collect_errors()
                if errors:
                    err = errors[0]
                    return False, {
                        "error": "lua runtime error",
                        "message": err.get("error", "Unknown error"),
                        "guid": err.get("guid", "-1"),
                    }
                return False, {
                    "error": f"No response within {timeout}s",
                    "type": "timeout",
                }

            # Strip the marker prefix to get the actual value
            raw_value = resp["message"][len(marker_tag) :]
            return True, {"returnValue": raw_value}

        except ConnectionError as e:
            return False, {"error": str(e), "type": "connection_error"}
        finally:
            self._stop_listener()

    def save_and_play(self, script, ui="", timeout=30.0):
        """Push a Global script to TTS via Save & Play (messageID 1).

        Returns (success: bool, result: dict).
        """
        try:
            self._start_listener()
        except ConnectionError as e:
            return False, {"error": str(e), "type": "connection_error"}

        try:
            self._send(
                {
                    "messageID": 1,
                    "scriptStates": [
                        {
                            "name": "Global",
                            "guid": "-1",
                            "script": script,
                            "ui": ui,
                        }
                    ],
                },
                timeout=10.0,
            )

            # Wait for TTS to send back all scripts after reload (messageID 1)
            resp = self._wait_for_response(
                lambda m: m.get("messageID") == 1,
                timeout=timeout,
            )

            if resp is None:
                return False, {
                    "error": f"No reload response within {timeout}s",
                    "type": "timeout",
                }

            # Wait for onLoad() to finish
            time.sleep(2.0)

            return True, {"status": "reloaded"}

        except ConnectionError as e:
            return False, {"error": str(e), "type": "connection_error"}
        finally:
            self._stop_listener()


# ==============================================================
# CLI Commands
# ==============================================================


def cmd_check_connection(args):
    """Health check command."""
    bridge = TTSBridge()
    success, result = bridge.check_connection(timeout=args.timeout)
    print(json.dumps(result, indent=2))
    sys.exit(0 if success else 2)


def _implicit_health_check(bridge, timeout=5.0):
    """Run health check before other commands. Exits on failure."""
    success, result = bridge.check_connection(timeout=timeout)
    if not success:
        print(json.dumps(result, indent=2))
        sys.exit(2)


def _make_print_lua(expr, return_id):
    """Wrap a Lua expression in a print() call with the bridge marker."""
    return f'print("{TTSBridge.MARKER}{return_id}:" .. tostring({expr}))'


def cmd_run_test(args):
    """Run tests via TCP."""
    bridge = TTSBridge()
    _implicit_health_check(bridge)

    filter_val = args.filter
    # Escape quotes in filter for Lua string
    safe_filter = filter_val.replace("\\", "\\\\").replace('"', '\\"')
    lua_code = _make_print_lua(f'runTests("{safe_filter}")', "test_results")

    success, resp = bridge.execute_lua(lua_code, return_id="test_results", timeout=args.timeout)
    if not success:
        print(json.dumps(resp, indent=2))
        sys.exit(2)

    return_val = resp.get("returnValue", "")
    try:
        results = json.loads(return_val)
    except (json.JSONDecodeError, TypeError):
        print(json.dumps({"error": "Failed to parse test results", "raw": return_val}, indent=2))
        sys.exit(2)

    print(json.dumps(results, indent=2))

    failed = results.get("summary", {}).get("failed", 0)
    sys.exit(1 if failed > 0 else 0)


def cmd_list_tests(args):
    """List registered tests via TCP."""
    bridge = TTSBridge()
    _implicit_health_check(bridge)

    lua_code = _make_print_lua("listTests()", "test_list")
    success, resp = bridge.execute_lua(lua_code, return_id="test_list", timeout=args.timeout)
    if not success:
        print(json.dumps(resp, indent=2))
        sys.exit(2)

    return_val = resp.get("returnValue", "")
    try:
        tests = json.loads(return_val)
    except (json.JSONDecodeError, TypeError):
        tests = return_val

    print(json.dumps(tests, indent=2))
    sys.exit(0)


def cmd_push(args):
    """Push built script to TTS via Save & Play."""
    bridge = TTSBridge()
    _implicit_health_check(bridge)

    script, ui = _load_script(args.script)

    success, result = bridge.save_and_play(script, ui=ui, timeout=args.timeout)
    print(json.dumps(result, indent=2))
    sys.exit(0 if success else 2)


def cmd_push_and_test(args):
    """Push script then run tests."""
    bridge = TTSBridge()
    _implicit_health_check(bridge)

    script, ui = _load_script(args.script)

    # Push
    success, result = bridge.save_and_play(script, ui=ui, timeout=args.timeout)
    if not success:
        print(json.dumps(result, indent=2))
        sys.exit(2)

    # Run tests
    filter_val = args.test
    safe_filter = filter_val.replace("\\", "\\\\").replace('"', '\\"')
    lua_code = _make_print_lua(f'runTests("{safe_filter}")', "test_results")

    success, resp = bridge.execute_lua(lua_code, return_id="test_results", timeout=args.timeout)
    if not success:
        print(json.dumps(resp, indent=2))
        sys.exit(2)

    return_val = resp.get("returnValue", "")
    try:
        results = json.loads(return_val)
    except (json.JSONDecodeError, TypeError):
        print(json.dumps({"error": "Failed to parse test results", "raw": return_val}, indent=2))
        sys.exit(2)

    print(json.dumps(results, indent=2))

    failed = results.get("summary", {}).get("failed", 0)
    sys.exit(1 if failed > 0 else 0)


def cmd_exec(args):
    """Execute arbitrary Lua."""
    bridge = TTSBridge()
    _implicit_health_check(bridge)

    # Capture the IIFE results in a table constructor, then tostring the first
    # element. MoonSharp (TTS's Lua) represents a zero-return call as a "void"
    # value that survives both local assignment and argument-position paren
    # truncation -- passing it to tostring expands to zero args -> "bad argument
    # #1 to 'tostring' (value expected)". A table constructor instead collects
    # zero values into an empty table (#t == 0 -> "nil"), while faithfully
    # preserving real returns, including a literal `false`.
    marker = f"{TTSBridge.MARKER}exec_result:"
    lua_code = (
        f"local __exec_t = {{(function() {args.lua_code} end)()}}; "
        f'print("{marker}" .. (#__exec_t == 0 and "nil" or tostring(__exec_t[1])))'
    )
    success, resp = bridge.execute_lua(lua_code, return_id="exec_result", timeout=args.timeout)
    if not success:
        print(json.dumps(resp, indent=2))
        sys.exit(2)

    return_val = resp.get("returnValue", "")
    # Try to pretty-print if JSON, otherwise print raw
    try:
        parsed = json.loads(return_val)
        print(json.dumps(parsed, indent=2))
    except (json.JSONDecodeError, TypeError):
        print(return_val)
    sys.exit(0)


# ==============================================================
# Helpers
# ==============================================================


def _load_script(path):
    """Load a Lua script from a save JSON file or raw .lua file.

    Returns (script: str, ui: str).
    """
    with open(path, encoding="utf-8") as f:
        content = f.read()

    if path.endswith(".json"):
        data = json.loads(content)
        script = data.get("LuaScript", "")
        ui = data.get("XmlUI", "")
        if not script:
            print(json.dumps({"error": f"No LuaScript found in {path}"}, indent=2))
            sys.exit(2)
        return script, ui
    else:
        # Raw Lua file. The UI comes from the .xml beside it when there is one
        # (build_lua.py --build-dir writes the pair); without it the push sends no UI.
        xml_path = os.path.splitext(path)[0] + ".xml"
        ui = ""
        if os.path.isfile(xml_path):
            with open(xml_path, encoding="utf-8") as f:
                ui = f.read()
        return content, ui


# ==============================================================
# Argument parser
# ==============================================================


def main():
    parser = argparse.ArgumentParser(description="TTS Test Bridge — push Lua and run tests in Tabletop Simulator")
    subparsers = parser.add_subparsers(dest="command", required=True)

    # check_connection
    p_check = subparsers.add_parser("check_connection", help="Health check: verify TTS is reachable")
    p_check.add_argument("--timeout", type=float, default=5.0, help="Timeout in seconds (default: 5)")
    p_check.set_defaults(func=cmd_check_connection)

    # run_test
    p_run = subparsers.add_parser("run_test", help="Run tests by name, @tag, or 'all'")
    p_run.add_argument("filter", help="Test name, @tag, or 'all'")
    p_run.add_argument("--timeout", type=float, default=15.0, help="Timeout in seconds (default: 15)")
    p_run.set_defaults(func=cmd_run_test)

    # list_tests
    p_list = subparsers.add_parser("list_tests", help="List all registered tests")
    p_list.add_argument("--timeout", type=float, default=15.0, help="Timeout in seconds (default: 15)")
    p_list.set_defaults(func=cmd_list_tests)

    # push
    p_push = subparsers.add_parser("push", help="Push built script to TTS via Save & Play")
    p_push.add_argument("--script", required=True, help="Path to save JSON or .lua file")
    p_push.add_argument("--timeout", type=float, default=30.0, help="Timeout in seconds (default: 30)")
    p_push.set_defaults(func=cmd_push)

    # push_and_test
    p_pt = subparsers.add_parser("push_and_test", help="Push script then run tests")
    p_pt.add_argument("--script", required=True, help="Path to save JSON or .lua file")
    p_pt.add_argument("--test", default="all", help="Test filter (default: all)")
    p_pt.add_argument("--timeout", type=float, default=30.0, help="Timeout in seconds (default: 30)")
    p_pt.set_defaults(func=cmd_push_and_test)

    # exec
    p_exec = subparsers.add_parser("exec", help="Execute arbitrary Lua in TTS")
    p_exec.add_argument("lua_code", help="Lua code to execute")
    p_exec.add_argument("--timeout", type=float, default=15.0, help="Timeout in seconds (default: 15)")
    p_exec.set_defaults(func=cmd_exec)

    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
