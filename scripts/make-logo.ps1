# Generate 1211Remote logo assets with GDI+ (no Pillow on this host).
# Outputs: <out>\<size>.bgra raw pixels (top-down BGRA) and <out>\<size>.png
param(
  [string]$Out = 'C:\1211Remote-build\branding-out'
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

if (Test-Path $Out) { Remove-Item $Out -Recurse -Force }
New-Item -ItemType Directory -Path $Out | Out-Null

function Get-RoundPath([single]$x, [single]$y, [single]$w, [single]$h, [single]$r) {
  $p = New-Object System.Drawing.Drawing2D.GraphicsPath
  $d = $r * 2
  $p.AddArc($x, $y, $d, $d, 180, 90)
  $p.AddArc(($x + $w - $d), $y, $d, $d, 270, 90)
  $p.AddArc(($x + $w - $d), ($y + $h - $d), $d, $d, 0, 90)
  $p.AddArc($x, ($y + $h - $d), $d, $d, 90, 90)
  $p.CloseFigure()
  return $p
}

function New-LogoBitmap([int]$s) {
  $bmp = New-Object System.Drawing.Bitmap($s, $s, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
  $g.Clear([System.Drawing.Color]::Transparent)

  # background: rounded square with diagonal gradient (blue -> teal)
  $pad = [single]($s * 0.03)
  $bg = Get-RoundPath $pad $pad ([single]($s - 2 * $pad)) ([single]($s - 2 * $pad)) ([single]($s * 0.23))
  $c1 = [System.Drawing.Color]::FromArgb(255, 43, 99, 255)
  $c2 = [System.Drawing.Color]::FromArgb(255, 12, 178, 166)
  $rect = New-Object System.Drawing.RectangleF(0, 0, $s, $s)
  $grad = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, $c1, $c2, [single]45)
  $grad.GammaCorrection = $true
  $g.FillPath($grad, $bg)

  # glyph: white rounded screen outline
  $sx = [single]($s * 0.235); $sy = [single]($s * 0.265)
  $sw = [single]($s * 0.53);  $sh = [single]($s * 0.375)
  $stroke = [single]($s * 0.072)
  if ($stroke -lt 1.2) { $stroke = 1.2 }
  $screen = Get-RoundPath (($sx + $stroke / 2)) (($sy + $stroke / 2)) ($sw - $stroke) ($sh - $stroke) ([single]($s * 0.055))
  $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::White, $stroke)
  $pen.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
  $g.DrawPath($pen, $screen)

  # glyph: filled cursor arrow inside the screen
  $pts = @(
    @(0.395, 0.325), @(0.395, 0.487), @(0.433, 0.449), @(0.461, 0.512),
    @(0.487, 0.500), @(0.459, 0.438), @(0.507, 0.429)
  )
  $poly = New-Object System.Drawing.Drawing2D.GraphicsPath
  $poly.AddPolygon([System.Drawing.PointF[]]@(
    (New-Object System.Drawing.PointF([single]($s * $pts[0][0]), [single]($s * $pts[0][1]))),
    (New-Object System.Drawing.PointF([single]($s * $pts[1][0]), [single]($s * $pts[1][1]))),
    (New-Object System.Drawing.PointF([single]($s * $pts[2][0]), [single]($s * $pts[2][1]))),
    (New-Object System.Drawing.PointF([single]($s * $pts[3][0]), [single]($s * $pts[3][1]))),
    (New-Object System.Drawing.PointF([single]($s * $pts[4][0]), [single]($s * $pts[4][1]))),
    (New-Object System.Drawing.PointF([single]($s * $pts[5][0]), [single]($s * $pts[5][1]))),
    (New-Object System.Drawing.PointF([single]($s * $pts[6][0]), [single]($s * $pts[6][1])))
  ))
  $white = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
  $g.FillPath($white, $poly)

  $g.Dispose()
  $pen.Dispose()
  $white.Dispose()
  $grad.Dispose()
  return $bmp
}

function Save-Raw([System.Drawing.Bitmap]$bmp, [string]$path) {
  $w = $bmp.Width
  $h = $bmp.Height
  $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
  $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $len = $data.Stride * $h
  $buf = New-Object byte[] $len
  [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $buf, 0, $len)
  $bmp.UnlockBits($data)
  [System.IO.File]::WriteAllBytes($path, $buf)
}

$sizes = @(16, 20, 24, 32, 40, 48, 64, 96, 128, 256)
foreach ($s in $sizes) {
  $bmp = New-LogoBitmap $s
  Save-Raw $bmp (Join-Path $Out "$s.bgra")
  if ($s -in @(32, 64, 128, 256)) {
    $bmp.Save((Join-Path $Out "$s.png"), [System.Drawing.Imaging.ImageFormat]::Png)
  }
  $bmp.Dispose()
}

# large master PNG for docs / preview
$master = New-LogoBitmap 512
$master.Save((Join-Path $Out 'logo-512.png'), [System.Drawing.Imaging.ImageFormat]::Png)
$master.Dispose()

Get-ChildItem $Out | Select-Object Name, Length | Format-Table -AutoSize | Out-String -Width 80
