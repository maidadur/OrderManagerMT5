<#
run_trade_guard.ps1

Portable launcher for mt5_trade_guard.py. Works on any machine: resolves its
own folder instead of hardcoding a path, and finds a real pythonw.exe instead
of relying on PATH order (the Windows Store "App Execution Alias" stub for
python/pythonw silently no-ops under Task Scheduler / non-interactive launch,
so it's explicitly skipped).

Usage:
  .\run_trade_guard.ps1            # just launch the guard now
  .\run_trade_guard.ps1 -Install   # (re)create the "MT5TradeGuard" logon task
                                    #  pointing at this machine's python, then exit
#>

param(
    [switch]$Install
)

$ErrorActionPreference = "Stop"
$ScriptDir  = $PSScriptRoot
$GuardPath  = Join-Path $ScriptDir "mt5_trade_guard.py"
$TaskName   = "MT5TradeGuard"

function Find-PythonW {
    $candidates = Get-Command pythonw.exe -All -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty Source
    $real = $candidates | Where-Object { $_ -notmatch '\\WindowsApps\\' }
    if ($real) { return $real | Select-Object -First 1 }
    if ($candidates) { return $candidates | Select-Object -First 1 }

    # py launcher fallback: ask it where the default interpreter lives
    $py = Get-Command py.exe -ErrorAction SilentlyContinue
    if ($py) {
        $pyHome = & py -c "import sys; print(sys.base_prefix)" 2>$null
        if ($pyHome) {
            $candidate = Join-Path $pyHome.Trim() "pythonw.exe"
            if (Test-Path $candidate) { return $candidate }
        }
    }
    throw "pythonw.exe not found. Install Python (python.org) and re-run."
}

if (-not (Test-Path $GuardPath)) {
    throw "mt5_trade_guard.py not found next to this script ($GuardPath)."
}

$PythonW = Find-PythonW

if ($Install) {
    $action    = New-ScheduledTaskAction -Execute $PythonW -Argument "`"$GuardPath`"" -WorkingDirectory $ScriptDir
    $trigger   = New-ScheduledTaskTrigger -AtLogOn
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 72)

    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings -Force | Out-Null

    Write-Host "Task '$TaskName' installed: runs $PythonW on logon for $env:USERNAME."
    return
}

Start-Process -FilePath $PythonW -ArgumentList "`"$GuardPath`"" -WorkingDirectory $ScriptDir
Write-Host "mt5_trade_guard started ($PythonW)."
