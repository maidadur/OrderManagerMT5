"""
MT5 trade guard, the visible part: the window with the limits of the day and the messages.

Runs in the user's session and only talks to core.py. Closing this process switches nothing off:
the previous limits stay in force and an account without limits is not allowed to trade.
"""

import json
import socket
import sys
import time
import tkinter as tk
import urllib.error
import urllib.request
from tkinter import ttk

CORE_URL = "http://127.0.0.1:8766"
WINDOW_PORT = 8768  # only one window process at a time

MONEY = (
    ("max_loss", "Убыток", "#c62828"),
    ("max_profit", "Прибыль", "#2e7d32"),
)
EXTRA = (
    ("max_trades", "Сделок, не больше", "шт."),
    ("max_losing", "Убыточных сделок, не больше", "шт."),
    ("pause_min", "Пауза после убытка", "мин"),
)

_opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def call(path, body=None):
    """(status, answer) from the core, or (None, {}) if it doesn't answer."""
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(CORE_URL + path, data=data, headers={"X-Guard": "1"})
    try:
        with _opener.open(request, timeout=2) as r:
            return r.status, json.load(r)
    except urllib.error.HTTPError as e:
        return e.code, json.load(e)
    except (OSError, ValueError):
        return None, {}


def show_value(value):
    return "" if not value else f"{value:g}" if isinstance(value, (int, float)) else str(value)


def center(window):
    window.update_idletasks()
    x = (window.winfo_screenwidth() - window.winfo_reqwidth()) // 2
    y = (window.winfo_screenheight() - window.winfo_reqheight()) // 3
    window.geometry(f"+{x}+{y}")


class LimitWindow(tk.Toplevel):
    def __init__(self, root, account):
        super().__init__(root)
        self.login = account["login"]
        self.title("Лимит на день")
        self.resizable(False, False)
        self.attributes("-topmost", True)
        self.protocol("WM_DELETE_WINDOW", lambda: self.error.set("Сначала подтверди лимит."))

        frame = ttk.Frame(self, padding=20)
        frame.grid()
        ttk.Label(frame, text="Лимит на сегодня", font=("Segoe UI", 16, "bold")).grid(columnspan=2, sticky="w")
        ttk.Label(frame, text=f"Счёт {self.login}, {account['server']}\n"
                              f"Баланс {account['balance']:.2f} {account['currency']}").grid(
            columnspan=2, sticky="w", pady=(4, 12))

        self.values = {}
        defaults = account["defaults"]
        self._money(frame, account["currency"], defaults).grid(columnspan=2, sticky="ew")
        self._extra(frame, defaults).grid(columnspan=2, sticky="ew", pady=(14, 0))

        ttk.Label(frame, foreground="#666", justify="left",
                  text="После подтверждения изменить значения можно только завтра.").grid(
            columnspan=2, sticky="w", pady=(12, 0))
        self.error = tk.StringVar()
        ttk.Label(frame, textvariable=self.error, foreground="#c00000", wraplength=340).grid(columnspan=2, sticky="w")
        button = ttk.Button(frame, text="Подтвердить", command=self.confirm)
        button.grid(columnspan=2, sticky="ew", pady=(8, 0), ipady=4)

        center(self)

    def _money(self, parent, currency, defaults):
        """The two amounts that end the day, large and in their own colours, apart from everything else."""
        box = ttk.Frame(parent)
        ttk.Label(box, text="Закрыть MT5 до завтра, если за день:").grid(columnspan=2, sticky="w", pady=(0, 6))
        for column, (key, label, colour) in enumerate(MONEY):
            box.columnconfigure(column, weight=1, uniform="money")
            card = tk.Frame(box, highlightbackground=colour, highlightthickness=2, padx=10, pady=8)
            card.grid(row=1, column=column, sticky="nsew", padx=(0, 5) if column == 0 else (5, 0))
            card.columnconfigure(0, weight=1)
            tk.Label(card, text=f"{label}, {currency}", fg=colour, font=("Segoe UI", 11, "bold")).grid(sticky="w")
            self._entry(card, key, defaults, 8, ("Segoe UI", 18, "bold")).grid(sticky="ew", pady=(4, 0))
            note = "обязательно" if key == "max_loss" else "пусто = без цели"
            tk.Label(card, text=note, fg="#666").grid(sticky="w")
        return box

    def _extra(self, parent, defaults):
        box = ttk.LabelFrame(parent, text="Дополнительные ограничения, пусто = выключено", padding=(10, 6))
        box.columnconfigure(0, weight=1)
        for row, (key, label, unit) in enumerate(EXTRA):
            ttk.Label(box, text=label).grid(row=row, column=0, sticky="w", pady=3)
            self._entry(box, key, defaults, 6).grid(row=row, column=1, sticky="e")
            ttk.Label(box, text=unit).grid(row=row, column=2, sticky="w", padx=(6, 0))
        ttk.Label(box, text="Часы торговли (Киев)").grid(row=len(EXTRA), column=0, sticky="w", pady=3)
        hours = ttk.Frame(box)
        hours.grid(row=len(EXTRA), column=1, columnspan=2, sticky="e")
        self._entry(hours, "hours_from", defaults, 6).grid(row=0, column=0)
        ttk.Label(hours, text=" – ").grid(row=0, column=1)
        self._entry(hours, "hours_to", defaults, 6).grid(row=0, column=2)
        return box

    def _entry(self, parent, key, defaults, width, font=None):
        self.values[key] = tk.StringVar(value=show_value(defaults.get(key)))
        entry = ttk.Entry(parent, textvariable=self.values[key], width=width, justify="right")
        if font:
            entry.configure(font=font)
        return entry

    def confirm(self):
        limits = {k: v.get().strip().replace(",", ".") for k, v in self.values.items()}
        status, answer = call("/confirm", {"login": self.login, "limits": limits})
        if status in (200, 409):
            self.destroy()
        else:
            self.error.set(answer.get("error") or "Guard не отвечает, попробуй через минуту.")


class App:
    def __init__(self):
        self.root = tk.Tk()
        self.root.withdraw()
        self.window = None
        self.message = None
        self.notice_id = None
        self.answered_at = time.monotonic()
        self.poll()

    def poll(self):
        status, state = call("/state")
        if status == 200:
            self.answered_at = time.monotonic()
            self.update_window(state["pending"])
            self.update_notice(state["notice"])
        elif time.monotonic() - self.answered_at > 120:
            self.root.destroy()  # the guard was removed; otherwise the scheduled task opens this again
            return
        self.root.after(1000, self.poll)

    def update_window(self, pending):
        open_ = self.window is not None and self.window.winfo_exists()
        if open_ and self.window.login not in [a["login"] for a in pending]:
            self.window.destroy()
            open_ = False
        if not open_ and pending:
            self.window = LimitWindow(self.root, pending[0])

    def update_notice(self, notice):
        # The id restarts with the core, so compare for "different", not for "newer".
        key = (notice["id"], notice["at"])
        if key == self.notice_id:
            return
        self.notice_id = key
        if not notice["text"] or time.time() - notice["at"] > 60:
            return
        if self.message is not None and self.message.winfo_exists():
            self.message.destroy()
        self.message = tk.Toplevel(self.root)
        self.message.title("MT5 Trade Guard")
        self.message.attributes("-topmost", True)
        self.message.resizable(False, False)
        ttk.Label(self.message, text=notice["text"], wraplength=360, padding=20).grid()
        ttk.Button(self.message, text="Понятно", command=self.message.destroy).grid(pady=(0, 16))
        center(self.message)


if __name__ == "__main__":
    single = socket.socket()
    try:
        single.bind(("127.0.0.1", WINDOW_PORT))
        single.listen()
    except OSError:
        sys.exit(0)  # already running
    App().root.mainloop()
