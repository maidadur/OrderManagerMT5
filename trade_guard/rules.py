"""Decision logic of the MT5 trade guard. No Windows, network or file access here, see core.py for that."""

import calendar
import re
import time
from datetime import datetime, timedelta

LIMIT_KEYS = ("max_loss", "max_profit", "max_trades", "max_losing", "pause_min", "hours_from", "hours_to")

KILL_AFTER = 5             # leaves the trade journal a moment to pull the last trades
KILL_NEW_POSITION_AFTER = 20  # time to close a position opened while trading is blocked
KILL_NO_DATA_AFTER = 90    # bridge or terminal silent
KILL_UNCONFIRMED_AFTER = 180  # account that never had limits
BREACH_AFTER = 3           # ignores a single odd reading
GONE_AFTER = 3             # a starting terminal may report no positions for a moment
SETTLE_AFTER_SWITCH = 20   # the terminal may show the previous account's history right after a switch
KEEP_DAYS = 7

_TIME = re.compile(r"([01]?\d|2[0-3])(?:[:.]([0-5]\d))?")

class Clock:
    """Wall clock that ignores changes of the Windows date while the guard is running."""

    def __init__(self, wall=time.time, mono=time.monotonic):
        self._wall, self._mono = wall, mono
        self._anchor = (wall(), mono())

    def now(self):
        wall, mono = self._wall(), self._mono()
        expected = self._anchor[0] + (mono - self._anchor[1])
        if abs(wall - expected) > 120:
            return expected
        self._anchor = (wall, mono)
        return wall


def clean_limits(raw):
    """Validate limits from the window. 0 or "" switches an optional limit off. Raises ValueError."""
    def number(key, kind):
        try:
            value = kind(raw.get(key) or 0)
        except (TypeError, ValueError):
            raise ValueError("Введи числа.")
        if not 0 <= value < 1e9:
            raise ValueError("Числа не могут быть отрицательными.")
        return value

    def clock_time(key):
        """"9", "9:00", "09.00" -> "09:00"."""
        text = str(raw.get(key) or "").strip()
        if not text:
            return ""
        match = _TIME.fullmatch(text)
        if not match:
            raise ValueError("Часы торговли: укажи время в виде 9:00.")
        return f"{int(match[1]):02}:{match[2] or '00'}"

    limits = {
        "max_loss": number("max_loss", float),
        "max_profit": number("max_profit", float),
        "max_trades": number("max_trades", int),
        "max_losing": number("max_losing", int),
        "pause_min": number("pause_min", int),
        "hours_from": clock_time("hours_from"),
        "hours_to": clock_time("hours_to"),
    }
    if limits["max_loss"] <= 0:
        raise ValueError("Укажи лимит убытка на день.")
    start, end = limits["hours_from"], limits["hours_to"]
    if (start or end) and (not start or not end or start == end):
        raise ValueError("Часы торговли: укажи разное время начала и конца или оставь оба поля пустыми.")
    return limits


def day_stats(deals, day):
    """Result of the trades of one day. Deal times are server wall-clock time."""
    start = calendar.timegm(datetime.strptime(day, "%Y-%m-%d").timetuple())
    today = [d for d in deals if start <= d["time"] < start + 86400]
    by_position = {}
    for d in today:
        by_position[d["position"]] = by_position.get(d["position"], 0.0) + d["net"]
    closed = {d["position"] for d in today if not d["opens"]}
    return {
        "pnl": round(sum(d["net"] for d in today), 2),
        "trades": len(closed),
        "losing": sorted(p for p in closed if round(by_position[p], 2) < 0),
        "opened": any(d["opens"] for d in today),
    }


def breach_reason(limits, stats):
    """The reached limit that ends the day for this account, or None."""
    if stats["pnl"] <= -limits["max_loss"]:
        return f"убыток за день {-stats['pnl']:.2f}, лимит {limits['max_loss']:.2f}"
    if limits["max_losing"] and len(stats["losing"]) >= limits["max_losing"]:
        return f"убыточных сделок {len(stats['losing'])}, лимит {limits['max_losing']}"
    if limits["max_trades"] and stats["trades"] >= limits["max_trades"]:
        return f"сделок {stats['trades']}, лимит {limits['max_trades']}"
    if limits["max_profit"] and stats["pnl"] >= limits["max_profit"]:
        return f"прибыль за день {stats['pnl']:.2f}, цель {limits['max_profit']:.2f}"
    return None


def in_hours(limits, hhmm):
    start, end = limits["hours_from"], limits["hours_to"]
    if not start:
        return True
    return start <= hhmm < end if start < end else hhmm >= start or hhmm < end


class Guard:
    """
    tick() gets the running terminals and what the bridge says about them, and returns the terminals to close.
    Every limit counts for its own account only: other accounts may go on trading in another terminal.

    state is a plain dict the caller saves after every change:
      days         {date: {"accounts": {login: account}}}, the accounts whose limits are fixed for that day:
                     limits, auto (fixed by trading, not by the window), blocked (reason, until tomorrow),
                     pause_until, losses (positions already counted for the pause),
                     frozen (positions open when the current restriction began; only these may run on)
      last_limits  {login: limits} confirmed most recently, the defaults of the next day
      last_login   account of the last confirmed limits
      positions    {login: {ticket: volume}} last seen open
      logins       {terminal path: login} last seen, for terminals the bridge says nothing about yet
    """

    def __init__(self, state, tz, clock):
        self.state = state
        for key, empty in (("days", {}), ("last_limits", {}), ("last_login", None), ("positions", {}), ("logins", {})):
            state.setdefault(key, empty)
        for day in state["days"].values():  # saved by a version that kept these for all accounts together
            for account in day["accounts"].values():
                for key, empty in (("blocked", None), ("pause_until", 0), ("losses", []), ("frozen", None)):
                    account.setdefault(key, empty)
        self._tz, self._clock = tz, clock
        self._timers = {}     # condition -> when it started
        self._touched = set()
        self._logins = {}     # (path, pid) -> login seen last
        self._owners = {}     # deal -> login it was first seen under
        self._seen = {}       # login -> info for the window, accounts opened today
        self._seen_day = None

    # ── queries ───────────────────────────────────────────────────────────────

    def local(self):
        return datetime.fromtimestamp(self._clock.now(), self._tz)

    def accounts(self):
        """Accounts whose limits are fixed for today."""
        day = self.local().strftime("%Y-%m-%d")
        if day not in self.state["days"]:
            self.state["days"][day] = {"accounts": {}}
            oldest = (self.local() - timedelta(days=KEEP_DAYS)).strftime("%Y-%m-%d")
            for old in [d for d in self.state["days"] if d < oldest]:
                del self.state["days"][old]
        if self._seen_day != day:
            self._seen_day = day
            self._seen, self._owners = {}, {}
        return self.state["days"][day]["accounts"]

    def pending(self):
        """Accounts opened today whose limits are not fixed yet, with the values to offer."""
        accounts = self.accounts()
        result = []
        for login, info in self._seen.items():
            if login in accounts:
                continue
            own = self.state["last_limits"].get(login)
            defaults = own
            if own is None:
                # Amounts of another account make no sense here: 500 is fine for 50k and fatal for 20.
                other = self.state["last_limits"].get(self.state["last_login"]) or {}
                defaults = {k: v for k, v in other.items() if k not in ("max_loss", "max_profit")}
            result.append({**info, "login": login, "known": own is not None, "defaults": defaults})
        return result

    def restriction(self, login):
        """Why this account may not trade right now, or None."""
        account = self.accounts().get(login)
        if account is None:
            return None
        if account["blocked"]:
            return f"Торговля на счёте {login} закрыта до завтра: {account['blocked']}."
        if self._clock.now() < account["pause_until"]:
            until = datetime.fromtimestamp(account["pause_until"], self._tz)
            return f"Счёт {login}: пауза после убытка до {until:%H:%M}."
        limits = account["limits"]
        if not in_hours(limits, self.local().strftime("%H:%M")):
            return f"Счёт {login}: часы торговли {limits['hours_from']}–{limits['hours_to']}."
        return None

    def restrictions(self):
        found = {login: self.restriction(login) for login in self.accounts()}
        return {login: reason for login, reason in found.items() if reason}

    def locked_today(self):
        return bool(self.accounts())

    # ── changes ───────────────────────────────────────────────────────────────

    def confirm(self, login, raw):
        """Fix today's limits. Raises ValueError on bad values, PermissionError if they are already fixed."""
        login = str(login)
        if login in self.accounts():
            raise PermissionError("Лимит на сегодня уже зафиксирован. Поменять можно завтра.")
        if login not in self._seen:
            raise ValueError("Этот счёт сегодня не открывался в MT5.")
        self._lock(login, clean_limits(raw), auto=False)

    def tick(self, running, readings):
        """running: [(path, pid)], readings: {path: bridge snapshot or None}. Returns [(path, pid, reason)]."""
        self.accounts()
        self._touched = set()
        for path, pid in running:
            data = readings.get(path)
            if data and data["login"]:
                self._observe((path, pid), {**data, "login": str(data["login"])})
        self._logins = {k: v for k, v in self._logins.items() if k in running}

        for login, account in self.accounts().items():
            if self.restriction(login) is None:
                account["frozen"] = None
            elif account["frozen"] is None:
                account["frozen"] = dict(self.state["positions"].get(login, {}))
        self._forget_closed(running, readings)

        kills = []
        for path, pid in running:
            verdict = self._verdict(path, readings.get(path))
            if verdict:
                kind, delay, reason = verdict
                if self._held((path, pid, kind), delay):
                    kills.append((path, pid, reason))
        self._timers = {k: v for k, v in self._timers.items() if k in self._touched}
        return kills

    # ── internals ─────────────────────────────────────────────────────────────

    def _held(self, key, seconds):
        """True once the condition has been reported on every tick for `seconds`."""
        self._touched.add(key)
        return self._clock.now() - self._timers.setdefault(key, self._clock.now()) >= seconds

    def _lock(self, login, limits, auto):
        self.accounts()[login] = {"limits": limits, "auto": auto, "blocked": None,
                                  "pause_until": 0, "losses": [], "frozen": None}
        self.state["last_limits"][login] = limits
        self.state["last_login"] = login

    def _observe(self, terminal, data):
        login = data["login"]
        previous = self._logins.get(terminal)
        if previous is not None and previous != login:
            if not self._held((terminal, "switch", login), SETTLE_AFTER_SWITCH):
                return
        self._logins[terminal] = login

        deals = []
        for d in data["deals"]:
            if self._owners.setdefault((d["ticket"], d["time"], d["position"]), login) == login:
                deals.append(d)
        if not data["trade_allowed"]:
            return  # investor login (the journal sync does this), nobody can trade on it

        self.state["positions"][login] = data["positions"]
        self.state["logins"][terminal[0]] = login
        self._seen[login] = {k: data[k] for k in ("server", "currency", "balance")}
        stats = day_stats(deals, self._seen_day)

        if login not in self.accounts():
            # Trading without confirming fixes the previous limits, so nobody can wait and raise them after a loss.
            if not (stats["opened"] and login in self.state["last_limits"]):
                return
            self._lock(login, self.state["last_limits"][login], auto=True)
        account = self.accounts()[login]
        limits = account["limits"]

        new_losses = [p for p in stats["losing"] if p not in account["losses"]]
        if new_losses:
            account["losses"].extend(new_losses)
            if limits["pause_min"]:
                account["pause_until"] = self._clock.now() + limits["pause_min"] * 60

        reason = breach_reason(limits, stats)
        if reason and not account["blocked"] and self._held(("breach", login), BREACH_AFTER):
            account["blocked"] = reason

    def _forget_closed(self, running, readings):
        """Drop closed positions from `frozen`, otherwise a silent bridge would keep MT5 open for them."""
        for path, _ in running:
            data = readings.get(path)
            login = str(data["login"]) if data and data["login"] else None
            frozen = self.accounts().get(login, {}).get("frozen") or {}
            for ticket in list(frozen):
                if ticket not in data["positions"] and self._held(("gone", login, ticket), GONE_AFTER):
                    del frozen[ticket]

    def _verdict(self, path, data):
        """(condition, seconds it must last, reason) for a terminal that has to be closed, else None."""
        if data is None:
            # Not known yet who is logged in. A terminal starts with the account it had before.
            login = self.state["logins"].get(path)
            reason = self.restriction(login)
            if reason and not self.accounts()[login]["frozen"]:
                return "restricted", KILL_AFTER, reason
            return "no data", KILL_NO_DATA_AFTER, "Guard не видит сделки: мост MT5 не отвечает."
        if not data["login"] or not data["trade_allowed"]:
            return None

        login = str(data["login"])
        reason = self.restriction(login)
        if reason:
            if not data["positions"]:
                return "restricted", KILL_AFTER, reason
            frozen = self.accounts()[login]["frozen"]
            if all(volume <= frozen.get(ticket, 0) for ticket, volume in data["positions"].items()):
                return None  # let it run to its stop or target, or be closed by hand
            return "new position", KILL_NEW_POSITION_AFTER, reason + " Новые позиции открывать нельзя."
        if login in self.accounts() or login in self.state["last_limits"]:
            return None
        return "unconfirmed", KILL_UNCONFIRMED_AFTER, "Сначала подтверди лимит на день, потом открой MT5 снова."
