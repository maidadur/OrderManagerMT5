<#
Removes the MT5 trade guard. If limits are already fixed for today, it is removed tomorrow.

  powershell -ExecutionPolicy Bypass -File trade_guard\uninstall.ps1
#>

$ErrorActionPreference = "Stop"
$answer = Invoke-RestMethod "http://127.0.0.1:8766/remove" -Method Post -Headers @{ "X-Guard" = "1" } -Body ""
Write-Host "The guard removes itself on $($answer.remove_from)."
Write-Host "Its files stay in $env:ProgramFiles\MT5TradeGuard and $env:ProgramData\MT5TradeGuard."
