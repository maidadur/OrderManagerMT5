"""
mt5_trade_guard.py

Standalone watchdog, independent of the EA process. OrdersManager.mq5 writes
its block flag into ITS OWN terminal data folder, as
MQL5\\Files\\OrdersManager_status_<account_login>.txt -- not the shared
Common\\Files folder, and namespaced by account login. Two isolation layers:

  1. Per data folder: each MT5 install/data-folder is normally one terminal
     instance. This script walks every MetaQuotes terminal data folder under
     %APPDATA%, and kills only the terminal64.exe process that owns a given
     data folder (matched via the data folder's origin.txt, which MT5 writes
     pointing back at the installation's terminal64.exe).

  2. Per account login: a data folder can be reused across logins (log out
     of one account, into another, in the same terminal). The account number
     is in the filename, and only the most-recently-written status file for
     a data folder is trusted, and only if it was written within the last
     STALE_SECONDS -- a live EA refreshes its flag every second, so a stale
     file left behind by a previous, now-logged-out account is ignored
     instead of wrongly blocking whatever account is running there now.

Other running terminals/accounts are left untouched.

Because the flag lives in the terminal's own Files folder (not Common), it
still survives disabling AutoTrading, removing the EA from the chart, or
closing MT5 -- the file keeps its last written value until the EA itself
clears it (next trading day / balance recovery per OrdersManager.mq5 logic).

Limitation: this only raises the cost of bypassing the block. Whoever has
admin rights on this Windows account can still stop this script itself
(Task Manager, Task Scheduler, Services). It is a friction/habit layer, not
a hard security boundary. For a real boundary, log in with the MT5 investor
(read-only) password instead of the trading password.
"""

import os
import sys
import time
import glob
import logging
import ctypes

import psutil

STATUS_FILE_GLOB = "OrdersManager_status_*.txt"
ORIGIN_FILE_NAME = "origin.txt"
POLL_SECONDS = 1
KILL_GRACE_SECONDS = 5  # grace window so the journal bridge can open MT5 and pull trade history first
STALE_SECONDS = 10      # EA rewrites its flag every ~1s while running; older = a leftover from a prior login
TERMINAL_PROCESS_NAMES = ("terminal64.exe", "terminal.exe")
LOG_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "mt5_trade_guard.log")


def terminal_root() -> str:
    appdata = os.environ["APPDATA"]  # C:\Users\<user>\AppData\Roaming
    return os.path.join(appdata, "MetaQuotes", "Terminal")


def read_text(path: str) -> str:
    try:
        with open(path, "r", encoding="ascii", errors="ignore") as f:
            return f.read().strip()
    except OSError:
        return ""


def account_login_from_filename(status_path: str) -> str:
    stem = os.path.splitext(os.path.basename(status_path))[0]  # OrdersManager_status_<login>
    return stem.rsplit("_", 1)[-1]


def current_status_file(data_dir: str):
    """The freshest, non-stale account status file for one data folder, or None.

    A data folder can carry status files from more than one account (past
    logins). Only the most recently written one reflects who is logged in
    now; if even that one hasn't been touched in STALE_SECONDS, the EA isn't
    actively running there and nothing should be trusted.
    """
    pattern = os.path.join(data_dir, "MQL5", "Files", STATUS_FILE_GLOB)
    candidates = glob.glob(pattern)
    if not candidates:
        return None
    newest = max(candidates, key=lambda p: os.path.getmtime(p))
    if time.time() - os.path.getmtime(newest) > STALE_SECONDS:
        return None
    return newest


def find_status_files() -> list:
    """One (data_dir, status_path, login) entry per data folder with a live flag."""
    root = terminal_root()
    results = []
    try:
        entries = os.listdir(root)
    except OSError:
        return results
    for name in entries:
        data_dir = os.path.join(root, name)
        status_path = current_status_file(data_dir)
        if status_path:
            results.append((data_dir, status_path, account_login_from_filename(status_path)))
    return results


def resolve_terminal_exe(data_dir: str) -> str:
    """Data folder -> installed terminal64.exe path, via origin.txt."""
    origin_path = os.path.join(data_dir, ORIGIN_FILE_NAME)
    origin = read_text(origin_path)
    if not origin:
        return ""
    # origin.txt holds the install dir, sometimes as a UTF-16 path with a BOM/
    # stray null bytes; strip anything read_text's ascii decode left behind.
    origin = origin.replace("\x00", "").strip()
    for exe_name in TERMINAL_PROCESS_NAMES:
        candidate = os.path.join(origin, exe_name)
        if os.path.isfile(candidate):
            return os.path.normcase(os.path.abspath(candidate))
    return ""


def find_terminal_processes() -> dict:
    """exe path (normcased) -> list of running processes at that path."""
    by_exe = {}
    for proc in psutil.process_iter(["name"]):
        try:
            name = (proc.info["name"] or "").lower()
            if name not in TERMINAL_PROCESS_NAMES:
                continue
            exe = proc.exe()
        except Exception:
            continue
        by_exe.setdefault(os.path.normcase(os.path.abspath(exe)), []).append(proc)
    return by_exe


def notify(title: str, message: str) -> None:
    # Blocking Win32 message box so it's visible even with no console attached.
    try:
        ctypes.windll.user32.MessageBoxW(0, message, title, 0x40 | 0x1000)  # MB_ICONINFORMATION | MB_SYSTEMMODAL
    except Exception:
        pass


def main() -> None:
    logging.basicConfig(
        filename=LOG_FILE,
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(message)s",
    )
    logging.info("watching %s\\*\\MQL5\\Files\\%s", terminal_root(), STATUS_FILE_GLOB)

    last_state = {}       # (data_dir, login) -> last seen status string
    pending_since = {}    # (data_dir, login, pid) -> timestamp first seen while PROHIBITED

    while True:
        status_files = find_status_files()
        procs_by_exe = None  # resolved lazily, only if something is PROHIBITED

        seen_keys = set()
        for data_dir, status_path, login in status_files:
            state_key = (data_dir, login)
            seen_keys.add(state_key)
            state = read_text(status_path).upper()
            if last_state.get(state_key) != state:
                logging.info("%s [account %s]: status changed: %s -> %s",
                             data_dir, login, last_state.get(state_key), state)
                last_state[state_key] = state

            if state != "PROHIBITED":
                continue

            exe_path = resolve_terminal_exe(data_dir)
            if not exe_path:
                logging.warning("%s [account %s]: PROHIBITED but could not resolve owning terminal exe",
                                 data_dir, login)
                continue

            if procs_by_exe is None:
                procs_by_exe = find_terminal_processes()

            running = procs_by_exe.get(exe_path, [])
            now = time.time()
            for proc in running:
                key = (data_dir, login, proc.pid)
                first_seen = pending_since.setdefault(key, now)
                if now - first_seen < KILL_GRACE_SECONDS:
                    continue
                try:
                    proc.kill()
                    logging.info("%s [account %s]: killed terminal pid %d (%s)",
                                 data_dir, login, proc.pid, exe_path)
                    notify("Trading blocked", "Daily risk limit hit — MT5 terminal closed.")
                    del pending_since[key]
                except (psutil.NoSuchProcess, psutil.AccessDenied):
                    continue

        # drop pending/kill-grace state for accounts no longer flagged or gone
        for key in list(pending_since):
            data_dir, login, _pid = key
            if (data_dir, login) not in seen_keys or last_state.get((data_dir, login)) != "PROHIBITED":
                del pending_since[key]

        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
