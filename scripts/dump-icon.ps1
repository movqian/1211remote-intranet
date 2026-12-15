param([string]$Exe, [string]$Out)
Add-Type -AssemblyName System.Drawing
$ico = [System.Drawing.Icon]::ExtractAssociatedIcon($Exe)
$bmp = $ico.ToBitmap()
$big = New-Object System.Drawing.Bitmap($bmp, 128, 128)
$big.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png)
$v = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Exe)
"ProductName = " + $v.ProductName
"saved " + $Out
