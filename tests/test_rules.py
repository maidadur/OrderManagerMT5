"""Run with:  python -m unittest discover tests   (works on any OS)."""

import calendar
import json
import os
import sys
import unittest
from datetime import datetime
from zoneinfo import ZoneInfo

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "trade_guard"))

from rules import Clock, Guard, clean_limits, in_hours

TZ = ZoneInfo("Europe/Kyiv")
T, PID = "C:/MT5/terminal64.exe", 10


class Sim:
    """A terminal on a simulated clock, one tick per second."""

    def __init__(self, at="2027-01-11 10:00", state=None):
        self.t = datetime.strptime(at, "%Y-%m-%d %H:%M").replace(tzinfo=TZ).timestamp()
        self.state = state if state is not None else {}
        self.guard = Guard(self.state, TZ, self)
        self.login, self.positions, self.deals, self.allowed = 1, {}, {1: []}, True
        self.bridge, self.open = True, True
        self.ticket = 100

    def now(self):
        return self.t

    def reading(self):
        if not self.bridge:
            return None
        return {"login": self.login, "server": "s", "currency": "USD", "balance": 20.0, "trade_allowed": self.allowed,
                "deals": list(self.deals.setdefault(self.login, [])), "positions": dict(self.positions)}

    def run(self, seconds):
        """Returns (seconds until the terminal was closed, reason) or None."""
        for i in range(seconds):
            kills = self.guard.tick([(T, PID)] if self.open else [], {T: self.reading()})
            if kills:
                return i, kills[0][2]
            self.t += 1
        return None

    def deal(self, position, net, opens):
        self.ticket += 1
        server = calendar.timegm(datetime.fromtimestamp(self.t, TZ).timetuple())
        self.deals.setdefault(self.login, []).append(
            {"ticket": self.ticket, "position": position, "time": server, "opens": opens, "net": net})

    def trade(self, net):
        position = self.ticket + 1
        self.deal(position, 0.0, True)
        self.deal(position, net, False)

    def confirm(self, login=1, **limits):
        self.guard.confirm(login, {"max_loss": 5, **limits})


def ready(at="2027-01-11 10:00", **limits):
    sim = Sim(at)
    sim.run(1)
    sim.confirm(**limits)
    return sim


class DailyWindow(unittest.TestCase):
    def test_window_offers_yesterdays_values_and_locks_after_confirm(self):
        sim = ready(max_loss=7, max_trades=3)
        self.assertEqual(sim.guard.pending(), [])
        with self.assertRaises(PermissionError):
            sim.confirm(max_loss=100)
        sim.t += 86400
        sim.run(1)
        [account] = sim.guard.pending()
        self.assertEqual((account["defaults"]["max_loss"], account["defaults"]["max_trades"]), (7, 3))
        sim.confirm(max_loss=6)
        self.assertEqual(sim.state["last_limits"]["1"]["max_loss"], 6)

    def test_trading_before_confirming_fixes_yesterdays_limits(self):
        sim = ready(max_loss=5)
        sim.t += 86400
        sim.run(5)
        sim.trade(-1)
        sim.run(1)
        self.assertEqual(sim.guard.pending(), [])
        with self.assertRaises(PermissionError):
            sim.confirm(max_loss=100)
        sim.trade(-4)
        self.assertIsNotNone(sim.run(15))

    def test_account_without_limits_may_not_stay_open(self):
        sim = Sim()
        seconds, reason = sim.run(300)
        self.assertEqual(seconds, 180)
        self.assertIn("подтверди", reason)
        sim.confirm()  # the window is still usable after the terminal was closed
        self.assertIsNone(sim.run(300))

    def test_new_account_gets_no_amounts_from_another_one(self):
        sim = ready(max_loss=500, max_trades=3)
        sim.login = 2
        sim.run(30)
        [account] = sim.guard.pending()
        self.assertEqual(account["login"], "2")
        self.assertEqual(account["defaults"]["max_trades"], 3)
        self.assertNotIn("max_loss", account["defaults"])

    def test_investor_login_needs_no_limits(self):
        sim = Sim()
        sim.allowed = False
        self.assertIsNone(sim.run(300))
        self.assertEqual(sim.guard.pending(), [])

    def test_limits_survive_a_restart(self):
        sim = ready(max_loss=5)
        again = Sim(state=json.loads(json.dumps(sim.state)))
        again.run(1)
        self.assertEqual(again.guard.pending(), [])

    def test_state_of_the_previous_version_is_accepted(self):
        old = {"days": {"2027-01-11": {"blocked": None, "pause_until": 0, "losses": [], "accounts": {
            "1": {"auto": False, "limits": clean_limits({"max_loss": 5})}}}}, "frozen": None}
        sim = Sim(state=old)
        self.assertIsNone(sim.run(30))
        sim.trade(-5)
        self.assertIsNotNone(sim.run(30))

    def test_values_are_validated(self):
        for bad in ({}, {"max_loss": 0}, {"max_loss": -1}, {"max_loss": "x"}, {"max_loss": "nan"},
                    {"max_loss": 5, "hours_from": "10:00"}, {"max_loss": 5, "hours_from": "25:00", "hours_to": "12:00"},
                    {"max_loss": 5, "hours_from": "9:00", "hours_to": "09:00"}):
            with self.assertRaises(ValueError, msg=bad):
                clean_limits(bad)

    def test_times_are_accepted_as_people_type_them(self):
        for start, end in (("9:00", "16:00"), ("9", "16"), ("09.00", " 16:00 ")):
            limits = clean_limits({"max_loss": 5, "hours_from": start, "hours_to": end})
            self.assertEqual((limits["hours_from"], limits["hours_to"]), ("09:00", "16:00"))


class Blocking(unittest.TestCase):
    def test_daily_loss_blocks_every_reopen_until_tomorrow(self):
        sim = ready()
        sim.trade(-3)
        self.assertIsNone(sim.run(60))
        sim.trade(-2)
        self.assertIn("убыток за день 5.00", sim.run(30)[1])
        sim.t += 3600
        self.assertLessEqual(sim.run(30)[0], 5)
        sim.bridge = False  # stopping the bridge doesn't help
        self.assertLessEqual(sim.run(30)[0], 5)
        sim.bridge = True
        sim.t += 86400
        self.assertIsNone(sim.run(60))

    def test_block_is_not_lifted_by_a_profit(self):
        sim = ready()
        sim.trade(-5)
        sim.run(30)
        sim.trade(50)
        self.assertIsNotNone(sim.run(30))

    def test_other_limits(self):
        for limits, results in (({"max_trades": 2}, (1, 1)), ({"max_losing": 2}, (-1, -1)), ({"max_profit": 4}, (2, 2))):
            sim = ready(**limits)
            sim.trade(results[0])
            self.assertIsNone(sim.run(30), limits)
            sim.trade(results[1])
            self.assertIsNotNone(sim.run(30), limits)

    def test_open_position_may_finish_but_not_new_ones(self):
        sim = ready()
        sim.positions = {"900": 0.1}
        sim.run(1)
        sim.trade(-5)
        self.assertIsNone(sim.run(600))
        sim.positions = {"900": 0.2}
        self.assertEqual(sim.run(60)[0], 20)
        sim.positions = {"900": 0.05}
        self.assertIsNone(sim.run(60))
        sim.positions = {"900": 0.05, "901": 0.1}
        self.assertEqual(sim.run(60)[0], 20)
        sim.positions = {}
        self.assertEqual(sim.run(60)[0], 5)

    def test_closed_position_does_not_keep_the_terminal_open(self):
        # 2026-12-28: two positions closed one after the other, then the bridge went silent.
        sim = ready(pause_min=5)
        sim.positions = {"900": 0.1, "901": 0.1}
        sim.run(1)
        sim.positions = {"901": 0.1}
        sim.trade(-3)
        self.assertIsNone(sim.run(30))
        sim.positions = {}
        sim.trade(-3)
        self.assertEqual(sim.run(30)[0], 5)
        sim.bridge = False
        self.assertLessEqual(sim.run(120)[0], 5)

    def test_open_position_missing_for_a_moment_stays_allowed(self):
        sim = ready()
        sim.positions = {"900": 0.1}
        sim.run(1)
        sim.trade(-5)
        sim.run(10)
        sim.positions = {}
        self.assertIsNone(sim.run(2))
        sim.positions = {"900": 0.1}
        self.assertIsNone(sim.run(120))

    def test_silent_bridge_closes_the_terminal(self):
        sim = ready()
        sim.bridge = False
        seconds, reason = sim.run(300)
        self.assertEqual(seconds, 90)
        self.assertIn("мост", reason)

    def test_pause_after_a_loss(self):
        sim = ready(pause_min=60)
        sim.trade(-1)
        self.assertIn("пауза", sim.run(30)[1])
        sim.t += 3000
        self.assertIsNotNone(sim.run(30))
        sim.t += 600
        self.assertIsNone(sim.run(300))  # the same loss doesn't start another pause

    def test_trading_hours(self):
        sim = ready("2027-01-11 11:59", hours_from="10:00", hours_to="12:00")
        self.assertIsNone(sim.run(59))
        self.assertIn("10:00–12:00", sim.run(30)[1])
        self.assertTrue(in_hours({"hours_from": "22:00", "hours_to": "02:00"}, "01:00"))

    def test_history_of_the_previous_account_is_not_counted(self):
        sim = ready()
        sim.trade(-4)
        sim.run(5)
        sim.login = 2
        sim.deals[2] = sim.deals[1]  # the terminal still shows the old history
        sim.run(60)
        self.assertEqual(sim.guard.restrictions(), {})
        sim.confirm(login=2, max_loss=3)
        sim.run(30)
        self.assertEqual(sim.guard.restrictions(), {})

    def test_yesterdays_deals_are_not_counted(self):
        sim = ready("2027-01-11 23:50")
        sim.trade(-4)
        sim.run(1200)
        sim.confirm()
        sim.trade(-4)
        self.assertIsNone(sim.run(30))


class OtherAccounts(unittest.TestCase):
    """A limit, pause or trading hours of one account don't touch the others."""

    SECOND = ("C:/MT5-2/terminal64.exe", 11)

    def both(self, sim, other_login, seconds=60):
        """Run two terminals side by side, returns the ones that were closed."""
        other = {**sim.reading(), "login": other_login, "deals": [], "positions": {}}
        closed = set()
        for _ in range(seconds):
            kills = sim.guard.tick([(T, PID), self.SECOND], {T: sim.reading(), self.SECOND[0]: other})
            closed |= {(path, pid) for path, pid, _ in kills}
            sim.t += 1
        return closed

    def test_only_the_terminal_of_the_blocked_account_is_closed(self):
        for limits, result in (({"max_profit": 4}, 4), ({}, -5), ({"max_trades": 1}, 1), ({"pause_min": 60}, -1)):
            sim = ready(**limits)
            sim.trade(result)
            self.assertEqual(self.both(sim, 2), {(T, PID)}, limits)
            self.assertEqual([a["login"] for a in sim.guard.pending()], ["2"])
            sim.confirm(login=2)
            self.assertEqual(self.both(sim, 2), {(T, PID)}, limits)

    def test_blocked_account_is_closed_in_any_terminal(self):
        sim = ready()
        sim.trade(-5)
        sim.run(30)
        kills = []
        for _ in range(10):
            kills += sim.guard.tick([self.SECOND], {self.SECOND[0]: sim.reading()})
            sim.t += 1
        self.assertTrue(kills)

    def test_each_account_has_its_own_limits(self):
        sim = ready(max_loss=5)
        sim.login = 2
        sim.run(30)
        sim.confirm(login=2, max_loss=500)
        sim.trade(-100)
        self.assertIsNone(sim.run(30))
        sim.trade(-400)
        self.assertIsNotNone(sim.run(30))
        self.assertEqual(list(sim.guard.restrictions()), ["2"])

    def test_journal_sync_of_a_blocked_account_is_left_alone(self):
        sim = ready()
        sim.trade(-5)
        sim.run(30)
        sim.allowed = False
        self.assertIsNone(sim.run(60))


class ClockTests(unittest.TestCase):
    def test_changed_windows_date_is_ignored(self):
        wall, mono = [1000.0], [0.0]
        clock = Clock(lambda: wall[0], lambda: mono[0])
        wall[0] += 86400
        mono[0] += 5
        self.assertEqual(clock.now(), 1005)
        wall[0], mono[0] = 1010.5, 10.0  # set back, normal drift
        self.assertEqual(clock.now(), 1010.5)


if __name__ == "__main__":
    unittest.main()
