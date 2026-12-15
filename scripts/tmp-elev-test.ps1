$out = Join-Path $env:TEMP 'elev-test.txt'
$lines = @()
$lines += 'whoami=' + (whoami)
$lines += 'elevated=' + ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
try {
    Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\sc.exe') -ArgumentList 'stop','1211Remote' -Verb RunAs -Wait -ErrorAction Stop
    $lines += 'runas=ok'
} catch {
    $lines += 'runas=err ' + $_.Exception.Message
}
Start-Sleep -Seconds 3
$lines += 'svc=' + (Get-Service 1211Remote -ErrorAction SilentlyContinue).Status
$lines -join "`n" | Out-File -FilePath $out -Encoding utf8
