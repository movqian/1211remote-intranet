param([string]$Exe, [string]$Out)
Add-Type -AssemblyName System.Drawing
$v = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Exe)
"ProductName = " + $v.ProductName
"FileVersion = " + $v.FileVersion
$ico = [System.Drawing.Icon]::ExtractAssociatedIcon($Exe)
"icon = " + $ico.Width + "x" + $ico.Height
$bmp = $ico.ToBitmap()
$bmp.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png)
"saved " + $Out
