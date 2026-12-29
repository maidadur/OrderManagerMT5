<#
Replaces the installed MT5 trade guard with the version in this folder. Run in PowerShell as administrator,
before the limits of the day are confirmed:

  powershell -ExecutionPolicy Bypass -File trade_guard\update.ps1
#>

$ErrorActionPreference = "Stop"
Write-Host "Updating the guard. Keep this window open until it says 'The guard is running'."
& "$PSScriptRoot\uninstall.ps1"
if ($LASTEXITCODE -ne 0) { exit 1 }
& "$PSScriptRoot\install.ps1"
