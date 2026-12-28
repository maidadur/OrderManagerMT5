"""
MT5 trade guard, background part. Installed by install.ps1 as a scheduled task that runs as SYSTEM.

Every second it looks for running MT5 terminals, asks the MT5 bridge (TradeJ/scripts/mt5_bridge_prod.py)
for their trades and closes the terminals once a limit of the day is reached. If the bridge is silent
it is started again, and if that doesn't help the terminal is closed as well.

Two processes run at all times and restart each other: `core.py main` and `core.py watch`. The scheduled
task starts them again within a minute if both are gone.
"""

import json
import logging
import logging.handlers
import os
import socket
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from zoneinfo import ZoneInfo

import psutil

from rules import Clock, Guard

MAIN_PORT, WATCH_PORT = 8766, 8767  # also make sure that each process runs only once
BRIDGE_URL = "http://127.0.0.1:8769/guard/state"  # guard_feed.py, started by the bridge
BRIDGE_TASK = "MT5BridgeProd"
BRIDGE_SCRIPTS = ("mt5_bridge_prod.py", "guard_feed.py")
CORE_TASK, WINDOW_TASK = "MT5TradeGuard", "MT5TradeGuardWindow"
TERMINALS = ("terminal64.exe", "terminal.exe")
READING_MAX_AGE = 10
BRIDGE_RESTART_EVERY = 30
DATA_DIR = os.environ.get("MT5_GUARD_DATA") or os.path.join(os.environ.get("ProgramData", "."), "MT5TradeGuard")
STATE_FILE = os.path.join(DATA_DIR, "state.json")
REMOVED_FILE = os.path.join(DATA_DIR, "removed")
# The trading day. Fixed here so that changing the Windows time zone doesn't start a new one.
TIME_ZONE = "Europe/Kyiv"

DETACHED = 0x00000008 | 0x00000200 if os.name == "nt" else 0  # DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP
NO_WINDOW = 0x08000000 if os.name == "nt" else 0

log = logging.getLogger("guard")


class LocalServer(ThreadingHTTPServer):
    allow_reuse_address = os.name != "nt"  # on Windows it would let a second copy take the same port
    daemon_threads = True


def alive(port):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=2):
            return True
    except OSError:
        return False


def start_twin(role):
    subprocess.Popen([sys.executable, "-E", "-s", os.path.abspath(__file__), role],
                     creationflags=DETACHED, close_fds=True,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def keep_twin(role, port):
    if not alive(port):
        log.info("starting %s", role)
        start_twin(role)


def run_quiet(*command):
    try:
        return subprocess.run(command, capture_output=True, timeout=30, creationflags=NO_WINDOW).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def load_state():
    try:
        with open(STATE_FILE, encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return {}
    except ValueError:
        log.error("state file is damaged, starting empty")
        return {}


def save_state(text):
    tmp = STATE_FILE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, STATE_FILE)


def running_terminals():
    result = []
    for proc in psutil.process_iter(["name"]):
        if (proc.info["name"] or "").lower() in TERMINALS:
            try:
                result.append((proc.exe(), proc.pid))
            except psutil.Error:
                continue
    return result


def stop_bridge():
    """Kill a hung bridge with its readers. They outlive its scheduled task and keep its port and log file busy."""
    for proc in psutil.process_iter(["name", "cmdline"]):
        name, cmdline = (proc.info["name"] or "").lower(), proc.info["cmdline"] or []
        if name.startswith("python") and any(os.path.basename(a) in BRIDGE_SCRIPTS for a in cmdline):
            try:
                proc.kill()
                proc.wait(5)
            except psutil.NoSuchProcess:
                continue
            except psutil.Error as e:
                log.error("cannot stop the bridge: %s", e)


def ask_bridge(paths):
    """{path: snapshot or None}. Raises OSError or ValueError if the bridge doesn't answer."""
    query = urllib.parse.urlencode([("path", p) for p in paths])
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open(f"{BRIDGE_URL}?{query}", timeout=3) as r:
        terminals = json.load(r)["terminals"]
    return {p: d if d and d["age"] <= READING_MAX_AGE else None for p, d in terminals.items()}


def protect_tasks():
    """Leave admins read access only, so the tasks can't be switched off with a click in Task Scheduler."""
    sddl = "O:SYG:SYD:P(A;;FA;;;SY)(A;;FR;;;BA)(A;;FR;;;AU)"
    script = ("$s = New-Object -ComObject Schedule.Service; $s.Connect(); "
              + "".join(f"$s.GetFolder('\\').GetTask('{t}').SetSecurityDescriptor('{sddl}', 0); "
                        for t in (CORE_TASK, WINDOW_TASK)))
    if not run_quiet("powershell", "-NoProfile", "-Command", "$ErrorActionPreference='Stop'; " + script):
        log.warning("could not protect the scheduled tasks")


class Core:
    def __init__(self):
        self.lock = threading.Lock()
        self.state = load_state()
        self.guard = Guard(self.state, ZoneInfo(TIME_ZONE), Clock())
        self.saved = None
        self.notice = {"id": 0, "text": "", "at": 0}
        self.bridge_ok_at = self.bridge_started_at = time.monotonic()

    def save(self):
        text = json.dumps(self.state, ensure_ascii=False)
        if text != self.saved:
            save_state(text)
            self.saved = text

    def say(self, text):
        if text != self.notice["text"] or time.time() - self.notice["at"] > 30:
            self.notice = {"id": self.notice["id"] + 1, "text": text, "at": time.time()}

    def step(self):
        """One pass. Returns False when the guard has to remove itself."""
        running = running_terminals()
        readings = {}
        if running:
            try:
                readings = ask_bridge(sorted({path for path, _ in running}))
                self.bridge_ok_at = time.monotonic()
            except (OSError, ValueError, KeyError, TypeError) as e:
                self.revive_bridge(e)
        else:
            self.bridge_ok_at = time.monotonic()

        with self.lock:
            accounts = set(self.guard.day()["accounts"])
            kills = self.guard.tick(running, readings)
            for login in set(self.guard.day()["accounts"]) - accounts:
                log.info("account %s traded before confirming, previous limits apply", login)
                self.say(f"Счёт {login}: ты начал торговать без подтверждения, действуют прошлые лимиты.")
            remove_from = self.state.get("remove_from")
            remove = bool(remove_from) and self.guard.local().strftime("%Y-%m-%d") >= remove_from
            self.save()
        for path, pid, reason in kills:
            self.kill(path, pid, reason)
        return not remove

    def revive_bridge(self, error):
        now = time.monotonic()
        if now - self.bridge_ok_at > 15 and now - self.bridge_started_at > BRIDGE_RESTART_EVERY:
            self.bridge_started_at = now
            log.warning("bridge does not answer (%s), restarting it with task %s", error, BRIDGE_TASK)
            stop_bridge()
            run_quiet("schtasks", "/run", "/tn", BRIDGE_TASK)

    def kill(self, path, pid, reason):
        try:
            proc = psutil.Process(pid)
            if proc.name().lower() not in TERMINALS:
                return
            proc.kill()
        except psutil.NoSuchProcess:
            return
        except psutil.Error as e:
            log.error("cannot close %s: %s", path, e)
            return
        log.info("closed %s (pid %d): %s", path, pid, reason)
        self.say("MT5 закрыт. " + reason)

    def request_removal(self):
        with self.lock:
            local = self.guard.local()
            if self.guard.locked_today():
                local = local.fromtimestamp(local.timestamp() + 86400, local.tzinfo)
            day = local.strftime("%Y-%m-%d")
            self.state["remove_from"] = min(day, self.state.get("remove_from") or day)
            self.save()
            log.info("removal requested, effective %s", self.state["remove_from"])
            return self.state["remove_from"]

    def remove(self):
        log.info("removing the guard")
        del self.state["remove_from"]
        self.save()
        with open(REMOVED_FILE, "w"):
            pass
        for task in (WINDOW_TASK, CORE_TASK):
            run_quiet("schtasks", "/delete", "/f", "/tn", task)


def make_handler(core):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            pass

        def reply(self, code, data):
            body = json.dumps(data, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path != "/state":
                return self.reply(404, {"error": "Not found"})
            with core.lock:
                self.reply(200, {"pending": core.guard.pending(), "notice": core.notice,
                                 "restriction": core.guard.restriction()})

        def do_POST(self):
            if self.headers.get("X-Guard") != "1":  # a web page can't send this header
                return self.reply(403, {"error": "Forbidden"})
            if self.path == "/remove":
                return self.reply(200, {"remove_from": core.request_removal()})
            if self.path != "/confirm":
                return self.reply(404, {"error": "Not found"})
            try:
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)))
                with core.lock:
                    core.guard.confirm(body["login"], body["limits"])
                    core.save()
            except PermissionError as e:
                return self.reply(409, {"error": str(e)})
            except (ValueError, KeyError, TypeError, AttributeError) as e:
                return self.reply(400, {"error": str(e)})
            log.info("limits confirmed for account %s: %s", body["login"], body["limits"])
            self.reply(200, {})

    return Handler


def setup_log(name):
    handler = logging.handlers.RotatingFileHandler(
        os.path.join(DATA_DIR, name), maxBytes=1_000_000, backupCount=2, encoding="utf-8")
    handler.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(message)s"))
    log.addHandler(handler)
    log.setLevel(logging.INFO)


def main():
    core = Core()
    try:
        server = LocalServer(("127.0.0.1", MAIN_PORT), make_handler(core))
    except OSError:
        return  # already running
    setup_log("guard.log")
    threading.Thread(target=server.serve_forever, daemon=True).start()
    log.info("guard started, pid %d", os.getpid())
    if os.name == "nt":
        protect_tasks()
    while True:
        try:
            if not core.step():
                core.remove()
                return
            keep_twin("watch", WATCH_PORT)
        except Exception:
            log.exception("step failed")
        time.sleep(1)


def watch():
    try:
        server = LocalServer(("127.0.0.1", WATCH_PORT), BaseHTTPRequestHandler)
    except OSError:
        return
    setup_log("watch.log")
    threading.Thread(target=server.serve_forever, daemon=True).start()
    while not os.path.exists(REMOVED_FILE):
        try:
            keep_twin("main", MAIN_PORT)
        except Exception:
            log.exception("watch failed")
        time.sleep(1)


if __name__ == "__main__":
    if not os.path.exists(REMOVED_FILE):
        watch() if sys.argv[1:] == ["watch"] else main()
