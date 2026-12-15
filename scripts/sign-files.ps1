# Sign 1211Remote binaries with the local self-signed code-signing certificate.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\sign-files.ps1 -Files <path...>
#
# Cert details (see deploy/README.md):
#   subject    CN=1211Remote, O=1211Remote, C=CN
#   thumbprint 67100A32C50CE4CDB11DEB7BFBB8225C5AACC560
#   public key C:\1211Remote-build\signing\1211remote-code.cer
#
# Signatures are timestamped (digicert), so they stay valid after the cert expires.
# A machine only shows "valid publisher" after scripts\trust-cert.ps1 has been run
# there; SmartScreen reputation is not affected either way.
param(
    [Parameter(Mandatory = $true, ValueFromRemainingArguments = $true)]
    [string[]]$Files
)
$ErrorActionPreference = 'Stop'
$thumbprint = '67100A32C50CE4CDB11DEB7BFBB8225C5AACC560'
$signtool = 'C:\Program Files (x86)\Windows Kits\10\bin\10.0.26100.0\x64\signtool.exe'
if (-not (Test-Path $signtool)) { throw "signtool not found: $signtool" }

$failed = 0
foreach ($f in $Files) {
    if (-not (Test-Path $f)) { Write-Host "[sign] missing $f" -ForegroundColor Red; $failed++; continue }
    & $signtool sign /sm /sha1 $thumbprint /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 $f | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Host "[sign] FAILED $f (exit $LASTEXITCODE)" -ForegroundColor Red; $failed++ }
    else { Write-Host "[sign] ok $f" -ForegroundColor Green }
}
if ($failed -gt 0) { exit 1 }
