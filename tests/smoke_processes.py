"""
End-to-end check of the real processes with a fake bridge and a fake terminal, about 45 seconds.
Run it while the guard is not installed:  python tests/smoke_processes.py
Needs psutil (and tzdata on Windows). Never touches a real MT5, the installed bridge or scheduled tasks.
"""

import calendar
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from zoneinfo import ZoneInfo

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "trade_guard"))
ROOT = os.environ.setdefault("SMOKE_ROOT", "") or tempfile.mkdtemp(prefix="guard_smoke_")
os.environ["SMOKE_ROOT"] = ROOT
os.environ["MT5_GUARD_DATA"] = ROOT

import psutil

import core

core.__file__ = os.path.abspath(__file__)  # twins are started from this file, so they are patched too
core.BRIDGE_URL = "http://127.0.0.1:18765/guard/state"
core.protect_tasks = lambda: None
core.stop_bridge = lambda: None
core.run_quiet = lambda *command: True
_all_terminals = core.running_terminals
core.running_terminals = lambda: [t for t in _all_terminals() if os.path.realpath(t[0]).startswith(os.path.realpath(ROOT))]

DEALS = []


class Bridge(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def do_GET(self):
        path = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)["path"][0]
        body = json.dumps({"terminals": {path: {
            "login": 77, "server": "Demo", "currency": "USD", "balance": 20.0, "trade_allowed": True,
            "deals": DEALS, "positions": {}, "age": 0.1}}}).encode()
        self.send_response(200)
        self.end_headers()
        self.wfile.write(body)


def open_terminal():
    exe = os.path.join(ROOT, "terminal64.exe")
    windows = os.name == "nt"
    if not os.path.exists(exe):
        shutil.copy(os.path.join(os.environ["SystemRoot"], "System32", "PING.EXE") if windows else shutil.which("sleep"), exe)
    return subprocess.Popen([exe, "-n", "300", "127.0.0.1"] if windows else [exe, "300"], stdout=subprocess.DEVNULL)


def confirm(loss):
    body = json.dumps({"login": "77", "limits": {"max_loss": loss}}).encode()
    request = urllib.request.Request("http://127.0.0.1:8766/confirm", body, {"X-Guard": "1"})
    try:
        return urllib.request.urlopen(request, timeout=5).status
    except urllib.error.HTTPError as e:
        return e.code


def guards(role):
    return [p for p in psutil.process_iter(["cmdline"])
            if (p.info["cmdline"] or [])[-1:] == [role] and "smoke_processes" in " ".join(p.info["cmdline"])]


def wait(condition, seconds):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if condition():
            return True
        time.sleep(0.25)
    return False


def check(name, ok):
    print("ok  " if ok else "FAIL", name, flush=True)
    return bool(ok)


def smoke():
    if core.alive(core.MAIN_PORT):
        sys.exit("The guard is running, stop it first.")
    threading.Thread(target=ThreadingHTTPServer(("127.0.0.1", 18765), Bridge).serve_forever, daemon=True).start()
    results, terminal = [], open_terminal()
    try:
        core.start_twin("main")
        results.append(check("both processes start", wait(lambda: core.alive(8766) and core.alive(8767), 10)))
        for role, port in (("main", 8766), ("watch", 8767)):
            old = guards(role)
            for p in old:
                p.kill()
            results.append(check(f"killed {role} comes back", old and wait(
                lambda: core.alive(port) and guards(role) and guards(role)[0].pid != old[0].pid, 10)))
        time.sleep(3)
        results.append(check("limits confirmed", confirm(5) == 200))
        results.append(check("second change refused", confirm(50) == 409))
        results.append(check("terminal still open", terminal.poll() is None))
        now = calendar.timegm(datetime.now(ZoneInfo(core.TIME_ZONE)).timetuple())
        DEALS.extend([{"ticket": 1, "position": 1, "time": now, "opens": True, "net": 0.0},
                      {"ticket": 2, "position": 1, "time": now, "opens": False, "net": -6.0}])
        results.append(check("closed at the limit", wait(lambda: terminal.poll() is not None, 15)))
        terminal = open_terminal()
        results.append(check("closed again after reopening", wait(lambda: terminal.poll() is not None, 10)))
    finally:
        with open(core.REMOVED_FILE, "w"):
            pass
        for p in guards("watch") + guards("main"):
            p.kill()
        if terminal.poll() is None:
            terminal.kill()
        print(open(os.path.join(ROOT, "guard.log"), encoding="utf-8").read())
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    {"main": core.main, "watch": core.watch}.get(sys.argv[-1], smoke)()
