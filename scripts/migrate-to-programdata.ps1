# 1211Remote server migration: user profile -> C:\ProgramData\1211Remote
# Idempotent: stops running services, copies (never deletes) payload, rewrites
# launchers, registers at-startup scheduled tasks, starts them, verifies ports.
# ASCII only on purpose: this file is read by Windows PowerShell 5.1 which
# mis-decodes UTF-8 without BOM.
#
# Layout after migration:
#   C:\ProgramData\1211Remote\runtime\node.exe          (self-contained, no global node needed)
#   C:\ProgramData\1211Remote\hbbs\hbbs.exe hbbr.exe id_ed25519*
#   C:\ProgramData\1211Remote\account\server.mjs proapi.mjs admin\ data\
#   C:\ProgramData\1211Remote\scripts\*.cmd             (launchers used by the tasks)
#   C:\ProgramData\1211Remote\logs\*.log
#
# Run:  powershell -ExecutionPolicy Bypass -File scripts\migrate-to-programdata.ps1

$ErrorActionPreference = 'Stop'
$src = 'C:\Users\Administrator\WorkBuddy\2026-12-11-14-10-10'
$P = 'C:\ProgramData\1211Remote'

function Say($m) { Write-Host "[migrate] $m" }

# ---------------------------------------------------------------- 0. preflight
if (-not (Test-Path $src)) { throw "source workspace not found: $src" }
foreach ($d in @("$P", "$P\runtime", "$P\hbbs", "$P\account", "$P\scripts", "$P\logs")) {
  New-Item -ItemType Directory -Force -Path $d | Out-Null
}

# ---------------------------------------------------------------- 1. stop
Say 'stopping running services (downtime starts here)'
Get-CimInstance Win32_Process | Where-Object { $_.Name -in @('hbbs.exe', 'hbbr.exe') } | ForEach-Object {
  Say ("  kill " + $_.Name + " pid=" + $_.ProcessId)
  Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
}
Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
  Where-Object { $_.CommandLine -like '*server.mjs*' } | ForEach-Object {
    Say ("  kill account pid=" + $_.ProcessId)
    Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
  }
Start-Sleep -Seconds 2

# ---------------------------------------------------------------- 2. payload
Say 'copying hbbs / hbbr / keys'
& robocopy "$src\deploy\server-bin" "$P\hbbs" /E /NFL /NDL /NJH /NJS /XF *.zip | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy hbbs failed: $LASTEXITCODE" }

Say 'copying account service (code + admin ui + database)'
& robocopy "$src\account-server" "$P\account" /E /NFL /NDL /NJH /NJS /XF *.log | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy account failed: $LASTEXITCODE" }
# the DB lives in account\data and must travel with its WAL, otherwise the last
# committed transactions (e.g. the admin password change) are lost
Get-ChildItem "$src\account-server\data" -Filter 'lanrc.db*' -ErrorAction SilentlyContinue |
  ForEach-Object { Copy-Item $_.FullName "$P\account\data\" -Force }

Say 'copying node runtime'
$node = 'C:\Program Files\nodejs\node.exe'
if (Test-Path $node) {
  if (-not (Test-Path "$P\runtime\node.exe") -or ((Get-Item $node).Length -ne (Get-Item "$P\runtime\node.exe" -ErrorAction SilentlyContinue).Length)) {
    Copy-Item $node "$P\runtime\node.exe" -Force
  }
  Say '  node.exe ok'
} else {
  Say '  WARNING: system node.exe not found, launchers will fall back to PATH'
}

# ---------------------------------------------------------------- 3. launchers
Say 'writing launchers'
$runHbbs = @'
@echo off
rem 1211Remote hbbs (ID / signal server). Started by task 1211Remote-hbbs.
cd /d "C:\ProgramData\1211Remote\hbbs"
if not defined RUST_LOG set RUST_LOG=info
hbbs.exe -r 192.0.2.1:21117 >> "C:\ProgramData\1211Remote\logs\hbbs.log" 2>&1
'@
$runHbbr = @'
@echo off
rem 1211Remote hbbr (relay). Started by task 1211Remote-hbbr.
cd /d "C:\ProgramData\1211Remote\hbbs"
hbbr.exe >> "C:\ProgramData\1211Remote\logs\hbbr.log" 2>&1
'@
$runAccount = @'
@echo off
rem 1211Remote account service (API + admin console). Started by task 1211Remote-Account.
cd /d "C:\ProgramData\1211Remote\account"
if not exist "data" mkdir "data"
set NODE_EXE=C:\ProgramData\1211Remote\runtime\node.exe
if not exist "%NODE_EXE%" set NODE_EXE=node.exe
"%NODE_EXE%" server.mjs >> "C:\ProgramData\1211Remote\logs\account.log" 2>&1
'@
# idempotent start: skip whatever is already listening, so watchdog can run often
$startAll = @'
@echo off
rem Idempotent starter for all three components. Runs from task 1211Remote-Watchdog
rem every 5 minutes and once at logon. Port check first: a second hbbs would share
rem UDP 21116 and make client IDs flap.
rem Uses Start-ScheduledTask (not schtasks) so the child process is owned by the
rem scheduler instead of this cmd's process tree.
setlocal
netstat -an | findstr ":5180" | findstr "LISTENING" >nul 2>&1
if errorlevel 1 powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-ScheduledTask -TaskName '1211Remote-Account'" >nul 2>&1
netstat -an | findstr ":21116" | findstr "LISTENING" >nul 2>&1
if errorlevel 1 powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-ScheduledTask -TaskName '1211Remote-hbbs'" >nul 2>&1
netstat -an | findstr ":21117" | findstr "LISTENING" >nul 2>&1
if errorlevel 1 powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-ScheduledTask -TaskName '1211Remote-hbbr'" >nul 2>&1
endlocal
'@
Set-Content -Path "$P\scripts\run-hbbs.cmd" -Value $runHbbs -Encoding ascii
Set-Content -Path "$P\scripts\run-hbbr.cmd" -Value $runHbbr -Encoding ascii
Set-Content -Path "$P\scripts\run-account.cmd" -Value $runAccount -Encoding ascii
Set-Content -Path "$P\scripts\start-all.cmd" -Value $startAll -Encoding ascii

# ---------------------------------------------------------------- 4. tasks
# at-startup + SYSTEM so the box is reachable before anybody logs in, which the
# old logon-only Startup shortcut could not do.
Say 'registering scheduled tasks (AtStartup, SYSTEM)'
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
  -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) `
  -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$startupTrigger = New-ScheduledTaskTrigger -AtStartup

$tasks = @(
  @{ Name = '1211Remote-hbbs';     Script = 'run-hbbs.cmd' },
  @{ Name = '1211Remote-hbbr';     Script = 'run-hbbr.cmd' },
  @{ Name = '1211Remote-Account'; Script = 'run-account.cmd' }
)
foreach ($t in $tasks) {
  $action = New-ScheduledTaskAction -Execute 'cmd.exe' `
    -Argument ('/c "' + $P + '\scripts\' + $t.Script + '"') -WorkingDirectory "$P\scripts"
  Register-ScheduledTask -TaskName $t.Name -Action $action -Trigger $startupTrigger `
    -Settings $settings -Principal $principal -Force | Out-Null
  Say ("  registered " + $t.Name)
}

# watchdog: every 5 minutes, restart anything that died / anything missing after
# a reboot where the at-startup task failed to fire
$wdAction = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument ('/c "' + $P + '\scripts\start-all.cmd"') -WorkingDirectory "$P\scripts"
$wdTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date).Date.AddMinutes(2) `
  -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration (New-TimeSpan -Days 3650)
Register-ScheduledTask -TaskName '1211Remote-Watchdog' -Action $wdAction -Trigger $wdTrigger `
  -Settings $settings -Principal $principal -Force | Out-Null
Say '  registered 1211Remote-Watchdog (every 5 min)'

# logon shortcut now only kicks the tasks instead of running binaries from the
# user profile (that copy is kept as a backup, not as the live service)
$startupDir = [Environment]::GetFolderPath('Startup')
$logonCmd = @'
@echo off
rem 1211Remote: services now live in C:\ProgramData\1211Remote and run as
rem SYSTEM tasks at boot. This only nudges them if they are not up yet.
call "C:\ProgramData\1211Remote\scripts\start-all.cmd"
'@
Set-Content -Path (Join-Path $startupDir '1211Remote.cmd') -Value $logonCmd -Encoding ascii
Say '  rewritten Startup shortcut'

# ---------------------------------------------------------------- 5. start
Say 'starting tasks'
foreach ($t in $tasks) { Start-ScheduledTask -TaskName $t.Name }
Start-Sleep -Seconds 6

Say 'waiting for ports'
$ports = @{ 5180 = 'account'; 21116 = 'hbbs'; 21117 = 'hbbr' }
foreach ($p in @(5180, 21116, 21117)) {
  $ok = $false
  for ($i = 0; $i -lt 20; $i++) {
    $line = netstat -an | Select-String (":" + $p + "\s") | Select-String "LISTENING"
    if ($line) { $ok = $true; break }
    Start-Sleep -Milliseconds 500
  }
  Say ("  " + $p + " " + $ports[$p] + " -> " + $(if ($ok) { 'LISTENING' } else { 'DOWN' }))
}

Say 'done. old copy in the workspace is kept as backup, nothing was deleted.'
