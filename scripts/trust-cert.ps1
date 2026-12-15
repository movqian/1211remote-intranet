# Install the 1211Remote self-signed code-signing certificate into the machine
# trust stores, so signed files show a valid signature instead of "unknown
# publisher".
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\trust-cert.ps1
#
# Needs an elevated shell. Run once per machine (or push via GPO / MDM).
# Undo:
#   Get-ChildItem Cert:\LocalMachine\Root, Cert:\LocalMachine\TrustedPublisher |
#     Where-Object { $_.Subject -like '*CN=1211Remote*' } | Remove-Item
#
# What this does NOT do: it does not make SmartScreen happy on machines that
# never ran this script. SmartScreen reputation is per-certificate and only
# builds up over time (or never, for self-signed), so unsigned-looking warnings
# can still appear on a fresh machine until this script has been run there.
param([string]$Cer = 'C:\1211Remote-build\signing\1211remote-code.cer')

$ErrorActionPreference = 'Stop'
if (-not (Test-Path $Cer)) { Write-Host "[cert] missing $Cer"; exit 1 }

$cert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new(
  (Resolve-Path $Cer).Path)
Write-Host ("[cert] subject: " + $cert.Subject)
Write-Host ("[cert] thumbprint: " + $cert.Thumbprint)

foreach ($store in @('Root', 'TrustedPublisher')) {
  $path = "Cert:\LocalMachine\$store"
  $already = Get-ChildItem $path | Where-Object { $_.Thumbprint -eq $cert.Thumbprint }
  if ($already) {
    Write-Host "[cert] already in $store"
    continue
  }
  $s = New-Object System.Security.Cryptography.X509Certificates.X509Store($store, 'LocalMachine')
  $s.Open('ReadWrite')
  $s.Add($cert)
  $s.Close()
  Write-Host "[cert] added to $store"
}

Write-Host '[cert] done. verify: Get-AuthenticodeSignature <file> should be Valid'
