<#
  1211远程 —— 把客户端指向我们自己的服务器（写入服务器地址 + 公钥）

  客户端默认会去连官方公共服务器；本脚本把「服务器地址」和「公钥」写进当前
  Windows 账号的配置文件，客户端下次启动就只连我们自己的服务器。

  写的位置：%APPDATA%\1211Remote\config\1211Remote2.toml 的 [options]
    custom-rendezvous-server = '192.0.2.1'
    key = 'REPLACE_WITH_YOUR_HBBS_PUBLIC_KEY'

  用法：
    powershell -ExecutionPolicy Bypass -File set-server.ps1 -Server 192.0.2.1
    powershell -ExecutionPolicy Bypass -File set-server.ps1 -Server 192.0.2.1 -Key REPLACE_WITH_YOUR_HBBS_PUBLIC_KEY -AllUsers
#>
param(
    [string]$Server = '',
    [string]$Key = '',
    [string]$ConfigPath = '',
    [switch]$AllUsers,
    [switch]$NoRestart
)

$ErrorActionPreference = 'Stop'
function Say($m, $c = 'Gray') { Write-Host $m -ForegroundColor $c }

# ---------------------------------------------------------------- 参数补全
if (-not $Server) {
    # 优先读安装包根目录的 server.txt
    $root = Split-Path $PSScriptRoot -Parent
    $serverFile = Join-Path $root 'server.txt'
    if (Test-Path $serverFile) {
        foreach ($line in Get-Content $serverFile) {
            if ($line -match '^\s*ServerIP\s*=\s*(\S+)') { $Server = $Matches[1] }
            if (-not $Key -and $line -match '^\s*ServerKey\s*=\s*(\S+)') { $Key = $Matches[1] }
        }
    }
}
if (-not $Server) { $Server = Read-Host '请输入服务器 IP（装服务器那台电脑的 IP，例如 192.0.2.1）' }
$Server = $Server.Trim().TrimEnd('/')
if (-not $Server) { throw '服务器地址不能为空。' }

if (-not $Key) {
    $pub = Join-Path (Split-Path $PSScriptRoot -Parent) '1-服务器端\hbbs\id_ed25519.pub'
    if (Test-Path $pub) { $Key = (Get-Content $pub -Raw).Trim() }
}
$Key = $Key.Trim()

Say ''
Say '1211远程 · 设置服务器地址' 'White'
Say "  服务器：$Server" 'DarkGray'
if ($Key) { Say "  公钥  ：$Key" 'DarkGray' } else { Say '  公钥  ：未提供（建议补上，否则客户端会提示信任未知服务器）' 'Yellow' }

# ---------------------------------------------------------------- 写文件
function Update-Config([string]$path) {
    $dir = Split-Path $path -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }

    $lines = New-Object 'System.Collections.Generic.List[string]'
    if (Test-Path $path) {
        foreach ($l in (Get-Content -LiteralPath $path -Encoding UTF8)) { $lines.Add($l) }
    }

    $optIdx = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim() -eq '[options]') { $optIdx = $i; break }
    }
    if ($optIdx -lt 0) {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim() -ne '') { $lines.Add('') }
        $lines.Add('[options]')
        $optIdx = $lines.Count - 1
    }

    $script:linesRef = $lines
    function Set-Opt([string]$name, [string]$value) {
        $arr = $script:linesRef
        $start = -1
        for ($i = 0; $i -lt $arr.Count; $i++) { if ($arr[$i].Trim() -eq '[options]') { $start = $i; break } }
        if ($start -lt 0) { $arr.Add('[options]'); $start = $arr.Count - 1 }
        $end = $arr.Count - 1
        for ($i = $start + 1; $i -lt $arr.Count; $i++) {
            if ($arr[$i].TrimStart().StartsWith('[')) { $end = $i - 1; break }
        }
        $pattern = '^\s*' + [regex]::Escape($name) + '\s*='
        for ($i = $start + 1; $i -le $end; $i++) {
            if ($arr[$i] -match $pattern) { $arr[$i] = "$name = '$value'"; return }
        }
        $arr.Insert($start + 1, "$name = '$value'")
    }

    Set-Opt 'custom-rendezvous-server' $Server
    if ($Key) { Set-Opt 'key' $Key }

    # UTF-8 无 BOM（客户端的 toml 解析器不接受 BOM）
    [IO.File]::WriteAllText($path, (($lines -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding($false)))
    Say "  已写入 $path" 'Green'
}

if ($ConfigPath) {
    Update-Config $ConfigPath
} elseif ($AllUsers) {
    Get-ChildItem 'C:\Users' -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $roaming = Join-Path $_.FullName 'AppData\Roaming'
        if (Test-Path $roaming) {
            Update-Config (Join-Path $roaming '1211Remote\config\1211Remote2.toml')
        }
    }
    $sys = Join-Path $env:WINDIR 'System32\config\systemprofile\AppData\Roaming\1211Remote\config\1211Remote2.toml'
    try { Update-Config $sys } catch { Say "  跳过服务账号配置：$($_.Exception.Message)" 'Yellow' }
} else {
    Update-Config (Join-Path $env:APPDATA '1211Remote\config\1211Remote2.toml')
}

# ---------------------------------------------------------------- 让改动生效
if (-not $NoRestart) {
    $gui = Get-Process -Name '1211Remote' -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 }
    if ($gui) {
        Say ''
        Say '  正在关闭已打开的客户端窗口，让新设置生效...' 'DarkGray'
        foreach ($p in $gui) { $p.CloseMainWindow() | Out-Null }
        Start-Sleep -Seconds 2
        Get-Process -Name '1211Remote' -ErrorAction SilentlyContinue |
            Where-Object { $_.MainWindowHandle -ne 0 } |
            Stop-Process -Force -ErrorAction SilentlyContinue
        Say '  已关闭。请重新双击桌面的「1211远程」图标。' 'Yellow'
    }
    $svc = Get-Service -Name '1211Remote' -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -ne 'Running') {
        try { Start-Service -Name '1211Remote'; Say '  已启动后台服务 1211Remote' 'Green' } catch { }
    }
}

Say ''
Say '设置完成。' 'Green'
Say '  如果客户端已经在运行：右键托盘图标 → 退出，再重新打开「1211远程」。' 'Gray'
Say '  验证：底部状态条变绿色 Ready、左栏出现本机 ID，就说明连上服务器了。' 'Gray'
