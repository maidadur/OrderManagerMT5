"""
mt5_trade_guard.py

Standalone watchdog, independent of the EA process. Polls the status flag
that OrdersManager.mq5 writes to MT5's shared "Common\\Files" folder and
kills the MT5 terminal process if trading is flagged PROHIBITED.

Because the flag lives in Common\\Files (not inside the EA/terminal data
folder), it survives disabling AutoTrading, removing the EA from the chart,
or closing MT5 — the file keeps its last written value until the EA itself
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
import logging
import ctypes

import psutil

STATUS_FILE_NAME = "OrdersManager_status.txt"
POLL_SECONDS = 1
KILL_GRACE_SECONDS = 5  # grace window so the journal bridge can open MT5 and pull trade history first
TERMINAL_PROCESS_NAMES = ("terminal64.exe", "terminal.exe")
LOG_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "mt5_trade_guard.log")


def common_files_path() -> str:
    appdata = os.environ["APPDATA"]  # C:\Users\<user>\AppData\Roaming
    return os.path.join(appdata, "MetaQuotes", "Terminal", "Common", "Files", STATUS_FILE_NAME)


def read_flag(path: str) -> str:
    try:
        with open(path, "r", encoding="ascii", errors="ignore") as f:
            return f.read().strip().upper()
    except FileNotFoundError:
        return "UNKNOWN"
    except OSError:
        return "UNKNOWN"


def find_terminals() -> list:
    procs = []
    for proc in psutil.process_iter(["name"]):
        try:
            name = (proc.info["name"] or "").lower()
            if name in TERMINAL_PROCESS_NAMES:
                procs.append(proc)
        except (psutil.NoSuchProcess, psutil.AccessDenied):
            continue
    return procs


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
    flag_path = common_files_path()
    logging.info("watching %s", flag_path)

    last_state = None
    pending_since = {}  # pid -> timestamp first seen while PROHIBITED
    while True:
        state = read_flag(flag_path)
        if state != last_state:
            logging.info("status changed: %s -> %s", last_state, state)
            last_state = state

        if state == "PROHIBITED":
            now = time.time()
            running = find_terminals()
            running_pids = {p.pid for p in running}
            for pid in list(pending_since):
                if pid not in running_pids:
                    del pending_since[pid]

            killed = 0
            for proc in running:
                first_seen = pending_since.setdefault(proc.pid, now)
                if now - first_seen < KILL_GRACE_SECONDS:
                    continue
                try:
                    proc.kill()
                    killed += 1
                    del pending_since[proc.pid]
                except (psutil.NoSuchProcess, psutil.AccessDenied):
                    continue

            if killed:
                logging.info("killed %d terminal process(es)", killed)
                notify("Trading blocked", "Daily risk limit hit — MT5 terminal closed.")
        else:
            pending_since.clear()

        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
