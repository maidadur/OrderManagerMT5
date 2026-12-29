<#
Installs the MT5 trade guard or replaces the installed version. Run in PowerShell as administrator, for an
update before the limits of the day are fixed:

  powershell -ExecutionPolicy Bypass -File trade_guard\install.ps1

Copies the guard and its own Python to Program Files, so that a SYSTEM task never runs files that any
program of the user can change, and creates two scheduled tasks:
  MT5TradeGuard        background part, SYSTEM, from boot
  MT5TradeGuardWindow  window with the limits, in the session of the current user
#>

$ErrorActionPreference = "Stop"
$AppDir   = Join-Path $env:ProgramFiles "MT5TradeGuard"
$DataDir  = Join-Path $env:ProgramData "MT5TradeGuard"
$CoreTask = "MT5TradeGuard"
$UiTask   = "MT5TradeGuardWindow"
$User     = [Security.Principal.WindowsIdentity]::GetCurrent().Name

function Test-Url($url) {
    try { (Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 5).StatusCode -eq 200 } catch { $false }
}
function Invoke-Checked($exe, $arguments) {
    & $exe @arguments | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "$exe failed with code $LASTEXITCODE" }
}

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Run this script as administrator."
}
Write-Host "Keep this window open until it says 'The guard is running'."

# Everything that can fail comes before the old version is removed, so that MT5 is not left without protection.
$installed = Test-Url "http://127.0.0.1:8766/state"
if ($installed) {
    $today = (Get-Content "$DataDir\state.json" -Raw -Encoding UTF8 | ConvertFrom-Json).days.(Get-Date -Format "yyyy-MM-dd")
    if ($today -and ($today.blocked -or @($today.accounts.PSObject.Properties).Count -gt 0)) {
        throw "Today's limits are already fixed. Nothing was changed. Run this tomorrow before confirming the limits."
    }
}
# Without the new bridge the guard sees no trades and would close MT5 after 90 seconds.
if (-not (Test-Url "http://127.0.0.1:8769/guard/state")) {
    throw "The guard feed of the MT5 bridge does not answer. Update E:\projects\TradeJ, stop the bridge from its tray icon and start task MT5BridgeProd."
}

# Find a full Python (with tkinter); the Microsoft Store alias in WindowsApps is not one.
$python = Get-Command python.exe -All -ErrorAction SilentlyContinue |
    Select-Object -ExpandProperty Source | Where-Object { $_ -notmatch '\\WindowsApps\\' } | Select-Object -First 1
if (-not $python) {
    $python = Get-ChildItem "$env:LOCALAPPDATA\Python\pythoncore-*-64\python.exe" -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
}
if (-not $python) { throw "Python not found." }
$base = (& $python -c "import tkinter, sys; print(sys.base_prefix)")
if ($LASTEXITCODE -ne 0) { throw "This Python has no tkinter: $python" }

Write-Host "Downloading libraries ..."
$libs = Join-Path $env:TEMP "MT5TradeGuardLibs"
Remove-Item $libs -Recurse -Force -ErrorAction SilentlyContinue
Invoke-Checked $python @("-m", "pip", "install", "--quiet", "--target", $libs, "psutil", "tzdata")

if ($installed) {
    & "$PSScriptRoot\uninstall.ps1"
    if ($LASTEXITCODE -ne 0) { throw "The old version was not removed." }
}

# Processes of older versions. The first guard used the same task name.
Stop-ScheduledTask -TaskName $CoreTask -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "Name like 'python%'" |
    Where-Object { $_.CommandLine -match 'mt5_trade_guard\.py|MT5TradeGuard\\app\\' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

# A previous installation left these folders readable only; take them back.
foreach ($dir in $AppDir, $DataDir) {
    New-Item -ItemType Directory -Force $dir | Out-Null
    Invoke-Checked icacls @($dir, "/setowner", "*S-1-5-32-544", "/T", "/C", "/Q")
    Invoke-Checked icacls @($dir, "/grant", "*S-1-5-32-544:(OI)(CI)F", "/T", "/C", "/Q")
}

Write-Host "Copying Python from $base ..."
robocopy $base "$AppDir\python" /MIR /XD __pycache__ test site-packages Scripts /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "Copying Python failed." }
New-Item -ItemType Directory -Force "$AppDir\app", $DataDir | Out-Null
Copy-Item "$PSScriptRoot\*.py" "$AppDir\app" -Force
Copy-Item "$libs\*" "$AppDir\app" -Recurse -Force
Remove-Item $libs -Recurse -Force
Remove-Item "$DataDir\removed" -ErrorAction SilentlyContinue
if (-not (Test-Path "$DataDir\guard.log")) { New-Item -ItemType File "$DataDir\guard.log" | Out-Null }

# SYSTEM may write, everybody else may read.
foreach ($dir in $AppDir, $DataDir) {
    Invoke-Checked icacls @($dir, "/inheritance:r", "/grant:r", "*S-1-5-18:(OI)(CI)F",
        "*S-1-5-32-544:(OI)(CI)RX", "*S-1-5-32-545:(OI)(CI)RX", "/Q")
    Invoke-Checked icacls @("$dir\*", "/reset", "/T", "/C", "/Q")  # files inherit the above
}

$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Seconds 0)
$everyMinute = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 1)
$pythonw = "$AppDir\python\pythonw.exe"

Register-ScheduledTask -Force -TaskName $CoreTask -Settings $settings `
    -Action (New-ScheduledTaskAction -Execute $pythonw -Argument "-E -s `"$AppDir\app\core.py`" main") `
    -Trigger (New-ScheduledTaskTrigger -AtStartup), $everyMinute `
    -Principal (New-ScheduledTaskPrincipal -UserId "S-1-5-18" -LogonType ServiceAccount -RunLevel Highest) | Out-Null
Register-ScheduledTask -Force -TaskName $UiTask -Settings $settings `
    -Action (New-ScheduledTaskAction -Execute $pythonw -Argument "-E -s `"$AppDir\app\window.py`"") `
    -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $User), $everyMinute `
    -Principal (New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited) | Out-Null

Start-ScheduledTask $CoreTask
Start-ScheduledTask $UiTask
for ($i = 0; $i -lt 20; $i++) {
    if (Test-Url "http://127.0.0.1:8766/state") {
        Write-Host "The guard is running. The window appears when MT5 is opened."
        return
    }
    Start-Sleep 1
}
throw "The guard did not start, see $DataDir\guard.log"
