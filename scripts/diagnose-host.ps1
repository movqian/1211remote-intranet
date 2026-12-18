<#
  diagnose-host.ps1 - run this ON THE MACHINE THAT CANNOT BE CONTROLLED (.150)
  Usage (normal PowerShell window is enough for -Fix; admin needed for firewall):
      powershell -ExecutionPolicy Bypass -File diagnose-host.ps1
      powershell -ExecutionPolicy Bypass -File diagnose-host.ps1 -Fix     (as Administrator)
  Output is plain ASCII so it is safe in cmd.exe / any codepage.
#>

param(
  [string]$Server = "192.0.2.1",
  [switch]$Fix
)

function L($msg) { Write-Host $msg }
function OK($msg)   { Write-Host ("[OK]   " + $msg) -ForegroundColor Green }
function BAD($msg)  { Write-Host ("[FAIL] " + $msg) -ForegroundColor Red }
function WARN($msg) { Write-Host ("[WARN] " + $msg) -ForegroundColor Yellow }

L "=============================================="
L " 1211Remote host diagnostic"
L " server: $Server"
L " host:   $env:COMPUTERNAME   time: $(Get-Date -Format 'HH:mm:ss')"
L "=============================================="
L ""

# ---------------------------------------------------------------- 1. process
L "--- 1. RustDesk process / service ---"
$procs = Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" -ErrorAction SilentlyContinue
if ($procs) {
  foreach ($p in $procs) {
    $cmd = $p.CommandLine
    if (-not $cmd) { $cmd = "" }
    if ($cmd.Length -gt 70) { $cmd = $cmd.Substring(0,70) }
    OK ("pid " + $p.ProcessId + " session " + $p.SessionId + "  " + $cmd)
  }
} else {
  BAD "no rustdesk.exe running - client is NOT running on this machine"
}
$svc = Get-Service -Name "RustDesk*" -ErrorAction SilentlyContinue
if ($svc) {
  foreach ($s in $svc) {
    if ($s.Status -eq "Running") { OK ("service " + $s.Name + " = " + $s.Status) }
    else { BAD ("service " + $s.Name + " = " + $s.Status) }
  }
} else {
  WARN "no RustDesk service found (portable install?)"
}
L ""

# ---------------------------------------------------------------- 2. config
L "--- 2. client config (server / key) ---"
$cfgDirs = @(
  (Join-Path $env:APPDATA "RustDesk\config\RustDesk2.toml"),
  "C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk\config\RustDesk2.toml"
)
$found = $false
foreach ($f in $cfgDirs) {
  if (Test-Path $f) {
    $found = $true
    L ("  file: " + $f)
    Select-String -Path $f -Pattern "rendezvous|relay|api|key" -ErrorAction SilentlyContinue |
      ForEach-Object { L ("    " + $_.Line.Trim()) }
    $txt = Get-Content $f -Raw
    if ($txt -match [regex]::Escape($Server)) { OK "points to $Server" }
    else { BAD "does NOT contain $Server - wrong server configured" }
    if ($txt -match "key\s*=\s*'([^']+)'") { OK ("key present, length " + $matches[1].Length) }
    else { BAD "key missing - client cannot register with this server" }
  }
}
if (-not $found) { BAD "no RustDesk2.toml found - client never configured" }
L ""

# ---------------------------------------------------------------- 3. server reachable
L "--- 3. reachable to server ---"
foreach ($p in 21115,21116,21117,21114) {
  $r = Test-NetConnection -ComputerName $Server -Port $p -InformationLevel Quiet -WarningAction SilentlyContinue
  if ($r) { OK ("tcp " + $Server + ":" + $p + " reachable") }
  else { BAD ("tcp " + $Server + ":" + $p + " NOT reachable") }
}
L ""

# ---------------------------------------------------------------- 4. firewall inbound
L "--- 4. inbound firewall rules for RustDesk ---"
$rules = Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object {
  $_.Direction -eq "Inbound" -and $_.Enabled -eq "True" -and $_.Action -eq "Allow"
}
$hit = @()
foreach ($r in $rules) {
  $app = ($r | Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue).Program
  if ($app -and ($app -like "*ustDesk*" -or $app -like "*RustDesk*")) { $hit += $r.DisplayName }
}
if ($hit.Count -gt 0) {
  foreach ($h in $hit) { OK ("allow rule: " + $h) }
} else {
  BAD "no inbound allow rule for RustDesk.exe - incoming control will be blocked"
}
L ""

# ---------------------------------------------------------------- 5. fix
if ($Fix) {
  L "--- 5. applying fix ---"
  $exe = ($procs | Where-Object { $_.CommandLine -notlike "*--service*" } | Select-Object -First 1).ExecutablePath
  if (-not $exe) { $exe = (Get-Process rustdesk -ErrorAction SilentlyContinue | Select-Object -First 1).Path }
  if (-not $exe) { $exe = "C:\Program Files\RustDesk\RustDesk.exe" }
  L ("  using exe: " + $exe)
  $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $isAdmin) {
    BAD "not running as Administrator - cannot add firewall rule. Re-run in an admin window."
  } else {
    Get-NetFirewallRule -DisplayName "1211Remote-In" -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
    New-NetFirewallRule -DisplayName "1211Remote-In" -Direction Inbound -Program $exe -Action Allow -Profile Any -ErrorAction Stop | Out-Null
    OK "added inbound allow rule 1211Remote-In"
    L "  restarting RustDesk service so the peer re-registers ..."
    Restart-Service -Name "RustDesk" -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 5
    OK ("service now: " + (Get-Service RustDesk).Status)
  }
  L ""
}

L "=============================================="
L " Send this whole output back."
L "=============================================="
