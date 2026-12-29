<#
Removes the MT5 trade guard. If limits are already fixed for today, it is removed tomorrow.

  powershell -ExecutionPolicy Bypass -File trade_guard\uninstall.ps1
#>

$ErrorActionPreference = "Stop"
$answer = Invoke-RestMethod "http://127.0.0.1:8766/remove" -Method Post -Headers @{ "X-Guard" = "1" } -Body ""
if ($answer.remove_from -ne (Get-Date -Format "yyyy-MM-dd")) {
    Write-Host "Today's limits are already fixed. The guard removes itself on $($answer.remove_from)."
    exit 1
}
Write-Host "Removing the guard, keep this window open ..."
for ($i = 0; $i -lt 30; $i++) {
    Start-Sleep 1
    try { Invoke-RestMethod "http://127.0.0.1:8766/state" -TimeoutSec 3 | Out-Null } catch {
        Write-Host "The guard is removed. MT5 is NOT protected until install.ps1 is run."
        exit 0
    }
}
throw "The guard is still running, see $env:ProgramData\MT5TradeGuard\guard.log"
