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

    state is a plain dict the caller saves after every change:
      days         {date: {"accounts": {login: {"limits", "auto"}}, "blocked", "pause_until", "losses"}}
      last_limits  {login: limits} confirmed most recently, the defaults of the next day
      positions    {login: {ticket: volume}} last seen open
      frozen       positions that were open when the current block began; only these may run on
    """

    def __init__(self, state, tz, clock):
        self.state = state
        for key, empty in (("days", {}), ("last_limits", {}), ("positions", {}), ("frozen", None), ("last_login", None)):
            state.setdefault(key, empty)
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

    def day(self):
        day = self.local().strftime("%Y-%m-%d")
        if day not in self.state["days"]:
            self.state["days"][day] = {"accounts": {}, "blocked": None, "pause_until": 0, "losses": []}
            oldest = (self.local() - timedelta(days=KEEP_DAYS)).strftime("%Y-%m-%d")
            for old in [d for d in self.state["days"] if d < oldest]:
                del self.state["days"][old]
        if self._seen_day != day:
            self._seen_day = day
            self._seen, self._owners = {}, {}
        return self.state["days"][day]

    def pending(self):
        """Accounts opened today whose limits are not fixed yet, with the values to offer."""
        day = self.day()
        if day["blocked"]:
            return []
        result = []
        for login, info in self._seen.items():
            if login in day["accounts"]:
                continue
            own = self.state["last_limits"].get(login)
            defaults = own
            if own is None:
                # Amounts of another account make no sense here: 500 is fine for 50k and fatal for 20.
                other = self.state["last_limits"].get(self.state["last_login"]) or {}
                defaults = {k: v for k, v in other.items() if k not in ("max_loss", "max_profit")}
            result.append({**info, "login": login, "known": own is not None, "defaults": defaults})
        return result

    def restriction(self):
        """Why nobody may trade right now, or None. The strictest account counts for all of them."""
        day = self.day()
        if day["blocked"]:
            return f"Торговля закрыта до завтра: {day['blocked']}."
        if self._clock.now() < day["pause_until"]:
            until = datetime.fromtimestamp(day["pause_until"], self._tz)
            return f"Пауза после убытка до {until:%H:%M}."
        hhmm = self.local().strftime("%H:%M")
        for account in day["accounts"].values():
            if not in_hours(account["limits"], hhmm):
                return f"Часы торговли: {account['limits']['hours_from']}–{account['limits']['hours_to']}."
        return None

    def locked_today(self):
        return bool(self.day()["accounts"] or self.day()["blocked"])

    # ── changes ───────────────────────────────────────────────────────────────

    def confirm(self, login, raw):
        """Fix today's limits. Raises ValueError on bad values, PermissionError if they are already fixed."""
        login = str(login)
        day = self.day()
        if login in day["accounts"] or day["blocked"]:
            raise PermissionError("Лимит на сегодня уже зафиксирован. Поменять можно завтра.")
        if login not in self._seen:
            raise ValueError("Этот счёт сегодня не открывался в MT5.")
        self._lock(login, clean_limits(raw), auto=False)

    def tick(self, running, readings):
        """running: [(path, pid)], readings: {path: bridge snapshot or None}. Returns [(path, pid, reason)]."""
        self.day()
        self._touched = set()
        for path, pid in running:
            data = readings.get(path)
            if data and data["login"]:
                self._observe((path, pid), {**data, "login": str(data["login"])})
        self._logins = {k: v for k, v in self._logins.items() if k in running}

        restriction = self.restriction()
        if restriction is None:
            self.state["frozen"] = None
        elif self.state["frozen"] is None:
            self.state["frozen"] = {login: dict(p) for login, p in self.state["positions"].items() if p}

        else:
            self._forget_closed(running, readings)

        kills = []
        for path, pid in running:
            verdict = self._verdict(readings.get(path), restriction)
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
        self.day()["accounts"][login] = {"limits": limits, "auto": auto}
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
        self._seen[login] = {k: data[k] for k in ("server", "currency", "balance")}
        day = self.day()
        stats = day_stats(deals, self._seen_day)

        if login not in day["accounts"]:
            # Trading without confirming fixes the previous limits, so nobody can wait and raise them after a loss.
            if not (stats["opened"] and login in self.state["last_limits"]) or day["blocked"]:
                return
            self._lock(login, self.state["last_limits"][login], auto=True)
        limits = day["accounts"][login]["limits"]

        new_losses = [f"{login}:{p}" for p in stats["losing"] if f"{login}:{p}" not in day["losses"]]
        if new_losses:
            day["losses"].extend(new_losses)
            if limits["pause_min"]:
                day["pause_until"] = self._clock.now() + limits["pause_min"] * 60

        reason = breach_reason(limits, stats)
        if reason and not day["blocked"] and self._held(("breach", login), BREACH_AFTER):
            day["blocked"] = reason

    def _forget_closed(self, running, readings):
        """Drop closed positions from `frozen`, otherwise a silent bridge would keep MT5 open for them."""
        for path, _ in running:
            data = readings.get(path)
            if not data or not data["login"]:
                continue
            frozen = self.state["frozen"].get(str(data["login"]), {})
            for ticket in list(frozen):
                if ticket not in data["positions"] and self._held(("gone", data["login"], ticket), GONE_AFTER):
                    del frozen[ticket]

    def _verdict(self, data, restriction):
        """(condition, seconds it must last, reason) for a terminal that has to be closed, else None."""
        no_data = ("no data", KILL_NO_DATA_AFTER, "Guard не видит сделки: мост MT5 не отвечает.")
        if restriction:
            frozen = self.state["frozen"]
            if data is None or not data["login"]:
                return no_data if any(frozen.values()) else ("restricted", KILL_AFTER, restriction)
            if not data["positions"]:
                return "restricted", KILL_AFTER, restriction
            allowed = frozen.get(str(data["login"]), {})
            if all(volume <= allowed.get(ticket, 0) for ticket, volume in data["positions"].items()):
                return None  # let it run to its stop or target, or be closed by hand
            return "new position", KILL_NEW_POSITION_AFTER, restriction + " Новые позиции открывать нельзя."
        if data is None:
            return no_data
        if not data["login"] or not data["trade_allowed"]:
            return None
        login = str(data["login"])
        if login in self.day()["accounts"] or login in self.state["last_limits"]:
            return None
        return "unconfirmed", KILL_UNCONFIRMED_AFTER, "Сначала подтверди лимит на день, потом открой MT5 снова."
