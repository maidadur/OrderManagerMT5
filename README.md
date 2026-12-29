# OrderManagerMT5

- `OrdersManager.mq5`: order panel (EA).
- `trade_guard/`: daily limits for MT5, independent of the EA.

## Trade guard

The first time an account is opened in MT5 on a day, a window asks for the limits of that day. It is filled
with the previous values. After **Подтвердить** they can't be changed until 00:00 Kyiv time.

| Field | When reached |
|---|---|
| Daily loss (required), losing trades, trades, daily profit | Closed until tomorrow |
| Pause after a loss | Closed for that many minutes |
| Trading hours (Kyiv time) | Closed outside of them |

"Closed" means the terminal where this account is logged in. Every account has its own limits, and other
accounts may go on trading in another terminal.

- Only closed trades count, including commission and swap. The guard never opens, changes or closes a position.
- Positions that were open when the block began may run on, and MT5 stays open for them. If a new one is
  opened, MT5 is closed after 20 seconds.
- Trading without confirming fixes the previous limits. An account that never had limits has 3 minutes to
  confirm them before MT5 is closed.
- If the bridge gives no data for 90 seconds, even after a restart, MT5 is closed.
- Accounts logged in with the investor password are ignored.
- The day follows server time, assumed to equal Kyiv time (GMT+2/+3, the usual MT5 server time).

### Install and remove

Needs the MT5 bridge from TradeJ with `guard_feed.py` running as the task `MT5BridgeProd`.
In PowerShell as administrator:

    powershell -ExecutionPolicy Bypass -File trade_guard\install.ps1

`uninstall.ps1` removes the guard, from tomorrow if limits are already fixed for today. To update, run
`update.ps1` the same way before confirming the limits of the day. Limits and logs are in `C:\ProgramData\MT5TradeGuard`.

### What it can't prevent

Trading from a phone, the web terminal, another platform or another PC. On this PC an administrator can still
break it on purpose, for example by taking ownership of its files or tasks.

### Tests

    python -m unittest discover tests
    python tests/smoke_processes.py     # real processes, fake bridge and terminal
