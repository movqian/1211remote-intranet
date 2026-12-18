<#
  1211远程 —— 服务器端一键安装（Windows）

  把本目录里的 hbbs / hbbr / 账号服务 / Node 运行时安装到本机，并注册成
  开机自动运行的“计划任务”，同时打开防火墙端口。全程不需要联网。

  安装完成后本机就是「服务器」：
    - hbbs  : ID 注册与信令（TCP 21115/21116/21118，UDP 21116）
    - hbbr  : 中继转发（TCP 21117/21119）
    - 账号服务: 网页接口 5180，客户端登录用的兼容接口 21114

  用法（在「一键安装服务器.cmd」上右键 → 以管理员身份运行）：
    powershell -ExecutionPolicy Bypass -File install-server.ps1
    powershell -ExecutionPolicy Bypass -File install-server.ps1 -ServerIP 192.0.2.1
#>
param(
    [string]$InstallDir = 'C:\ProgramData\1211Remote',
    [string]$ServerIP = '',
    [string]$TaskPrefix = '1211Remote',
    [switch]$SkipFirewall,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot

function Say($m, $c = 'Gray') { Write-Host $m -ForegroundColor $c }
function Step($m) { Write-Host "`n=== $m ===" -ForegroundColor Cyan }
function Ok($m) { Write-Host "  [OK] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "  [!] $m" -ForegroundColor Yellow }

# ---------------------------------------------------------------- 0. 检查
function Assert-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw '需要管理员权限：请在这个脚本上右键 → 以管理员身份运行，或运行同目录的「一键安装服务器.cmd」。'
    }
}

Assert-Admin
if (-not [Environment]::Is64BitOperatingSystem) { throw '本程序只支持 64 位 Windows。' }

Say '1211远程 · 服务器端安装' 'White'
Say "安装目录：$InstallDir" 'DarkGray'

# ---------------------------------------------------------------- 1. 取本机 IP
function Get-LanIP {
    try {
        $route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop |
            Sort-Object RouteMetric | Select-Object -First 1
        if ($route) {
            $ip = Get-NetIPAddress -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop |
                Where-Object { $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1
            if ($ip) { return $ip.IPAddress }
        }
    } catch { }
    $alt = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
        Select-Object -First 1
    if ($alt) { return $alt.IPAddress }
    return ''
}

if (-not $ServerIP) { $ServerIP = Get-LanIP }
if (-not $ServerIP) { throw '没有检测到本机局域网 IP，请手动加参数：-ServerIP 192.0.2.1' }
Ok "本机服务器地址：$ServerIP"

# 服务器密钥在复制文件后处理：已有密钥沿用，没有则用 rustdesk-utils.exe 首次生成（见 2/7）。

# ---------------------------------------------------------------- 2. 停旧服务
$taskNames = @("$TaskPrefix-hbbs", "$TaskPrefix-hbbr", "$TaskPrefix-Account", "$TaskPrefix-Watchdog")
Step '1/7 停止旧的 1211Remote 服务端（如果之前装过）'
foreach ($t in $taskNames) {
    if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) {
        Stop-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue
    }
}
Get-Process hbbs, hbbr -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
# 只结束跑 server.mjs 的 node，别误伤别的 node 程序
Get-CimInstance Win32_Process -Filter "Name='node.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like '*server.mjs*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Seconds 2
Ok '旧进程已清理'

# ---------------------------------------------------------------- 3. 拷文件
Step "2/7 复制程序到 $InstallDir"
if (-not (Test-Path $InstallDir)) { New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null }
foreach ($d in @('hbbs', 'account', 'runtime', 'scripts', 'tasks')) {
    $src = Join-Path $here $d
    if (-not (Test-Path $src)) { throw "安装包不完整：缺少目录 $src" }
    $dst = Join-Path $InstallDir $d
    if (-not (Test-Path $dst)) { New-Item -ItemType Directory -Force -Path $dst | Out-Null }
    if ($d -eq 'hbbs') {
        # 密钥文件不随安装包分发：只复制程序，目标机已有密钥原样保留
        Get-ChildItem -LiteralPath $src -File | Where-Object { $_.Name -notin @('id_ed25519', 'id_ed25519.pub') } |
            ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $dst $_.Name) -Force }
    } else {
        Copy-Item (Join-Path $src '*') $dst -Recurse -Force
    }
}
# 数据目录：已有数据库就不动（保留账号），没有才新建
$dataDir = Join-Path $InstallDir 'account\data'
if (-not (Test-Path $dataDir)) { New-Item -ItemType Directory -Force -Path $dataDir | Out-Null }
$logDir = Join-Path $InstallDir 'logs'
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }

# ---------------------------------------------------------------- 3.5 服务器密钥
# 安装包默认不含任何密钥：已有密钥（升级/迁移/重装）直接沿用；若安装包 hbbs 目录里
# 手工放了一对密钥（迁移场景）则复制进来；都没有时现场生成一对新密钥。
$keyDir = Join-Path $InstallDir 'hbbs'
$secFile = Join-Path $keyDir 'id_ed25519'
$pubFile = Join-Path $keyDir 'id_ed25519.pub'
$pkgSec = Join-Path $here 'hbbs\id_ed25519'
$pkgPub = Join-Path $here 'hbbs\id_ed25519.pub'
if ((Test-Path $secFile) -and (Test-Path $pubFile)) {
    $pubKey = (Get-Content -LiteralPath $pubFile -Raw).Trim()
    Ok "检测到服务器已有密钥，继续沿用（公钥：$pubKey）"
} else {
    if ((Test-Path $secFile) -or (Test-Path $pubFile)) {
        Warn '密钥文件不完整（只存在其中一个），将重新生成一对新密钥。'
        Remove-Item -LiteralPath $secFile, $pubFile -Force -ErrorAction SilentlyContinue
    }
    if ((Test-Path $pkgSec) -and (Test-Path $pkgPub)) {
        Copy-Item -LiteralPath $pkgSec -Destination $secFile -Force
        Copy-Item -LiteralPath $pkgPub -Destination $pubFile -Force
        $pubKey = (Get-Content -LiteralPath $pubFile -Raw).Trim()
        Ok "已导入安装包 hbbs 目录中指定的密钥（迁移场景，公钥：$pubKey）"
    } else {
        $genUtil = Join-Path $keyDir 'rustdesk-utils.exe'
        if (-not (Test-Path $genUtil)) { throw "安装包不完整：缺少 $genUtil（首次安装需要它生成服务器密钥）" }
        Say '  首次安装：正在生成新的 hbbs 密钥对...' 'DarkGray'
        $genOut = (& $genUtil genkeypair 2>&1 | Out-String)
        $pubKey = ''
        $secKey = ''
        foreach ($line in ($genOut -split "`r?`n")) {
            if ($line -match '^\s*Public Key:\s*(\S+)\s*$') { $pubKey = $Matches[1] }
            elseif ($line -match '^\s*Secret Key:\s*(\S+)\s*$') { $secKey = $Matches[1] }
        }
        if (-not $pubKey -or -not $secKey) { throw "生成服务器密钥失败：$genOut" }
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [IO.File]::WriteAllText($pubFile, $pubKey, $utf8NoBom)
        [IO.File]::WriteAllText($secFile, $secKey, $utf8NoBom)
        Ok "已生成新的服务器密钥对（公钥：$pubKey）"
        Warn "私钥文件：$secFile —— 请备份，切勿外传或上传公开仓库。"
    }
}
Ok "文件已就位（$( (Get-ChildItem $InstallDir -Recurse -File | Measure-Object).Count ) 个文件）"

# ---------------------------------------------------------------- 4. 写启动脚本
Step '3/7 生成启动脚本（把中继地址写成本机 IP）'
$runHbbs = Join-Path $InstallDir 'scripts\run-hbbs.cmd'
$content = @"
@echo off
rem 1211Remote hbbs (ID / signal server). Started by task 1211Remote-hbbs.
cd /d "$InstallDir\hbbs"
if not defined RUST_LOG set RUST_LOG=info
hbbs.exe -r ${ServerIP}:21117 >> "$InstallDir\logs\hbbs.log" 2>&1
"@
Set-Content -Path $runHbbs -Value $content -Encoding ASCII

$runHbbr = Join-Path $InstallDir 'scripts\run-hbbr.cmd'
Set-Content -Path $runHbbr -Encoding ASCII -Value @"
@echo off
rem 1211Remote hbbr (relay). Started by task 1211Remote-hbbr.
cd /d "$InstallDir\hbbs"
hbbr.exe >> "$InstallDir\logs\hbbr.log" 2>&1
"@

$runAccount = Join-Path $InstallDir 'scripts\run-account.cmd'
Set-Content -Path $runAccount -Encoding ASCII -Value @"
@echo off
rem 1211Remote account service (API + admin console). Started by task 1211Remote-Account.
cd /d "$InstallDir\account"
if not exist "data" mkdir "data"
set NODE_EXE=$InstallDir\runtime\node.exe
if not exist "%NODE_EXE%" set NODE_EXE=node.exe
"%NODE_EXE%" server.mjs >> "$InstallDir\logs\account.log" 2>&1
"@
Ok 'run-hbbs.cmd / run-hbbr.cmd / run-account.cmd 已生成'

# ---------------------------------------------------------------- 5. 计划任务
Step '4/7 注册开机自启的计划任务'
foreach ($n in $taskNames) {
    $suffix = $n.Substring($TaskPrefix.Length)          # -hbbs / -hbbr / -Account / -Watchdog
    $xmlPath = Join-Path $here "tasks\1211Remote$suffix.xml"
    if (-not (Test-Path $xmlPath)) { throw "安装包不完整：缺少 $xmlPath" }
    $xml = Get-Content $xmlPath -Raw -Encoding Unicode
    # 计划任务里的路径默认就是 C:\ProgramData\1211Remote；装到别处时替换成实际目录
    $xml = $xml.Replace('C:\ProgramData\1211Remote', $InstallDir)
    if ($TaskPrefix -ne '1211Remote') {
        $xml = $xml.Replace('<URI>\1211Remote-', "<URI>\$TaskPrefix-")
    }
    Register-ScheduledTask -TaskName $n -Xml $xml -Force | Out-Null
    Ok "已注册 $n"
}

# ---------------------------------------------------------------- 6. 防火墙
if (-not $SkipFirewall) {
    Step '5/7 打开防火墙端口'
    $rules = @(
        @{ Name = '1211Remote-hbbs-tcp'; Ports = '21115,21116,21118'; Proto = 'TCP'; Desc = '1211Remote ID/信令服务（TCP）' },
        @{ Name = '1211Remote-hbbs-udp'; Ports = '21116'; Proto = 'UDP'; Desc = '1211Remote ID/信令服务（UDP）' },
        @{ Name = '1211Remote-hbbr-tcp'; Ports = '21117,21119'; Proto = 'TCP'; Desc = '1211Remote 中继服务' },
        @{ Name = '1211Remote-account'; Ports = '5180'; Proto = 'TCP'; Desc = '1211Remote 账号服务' },
        @{ Name = '1211Remote-account-api'; Ports = '21114'; Proto = 'TCP'; Desc = '1211Remote 账号服务（客户端兼容接口）' }
    )
    foreach ($r in $rules) {
        Get-NetFirewallRule -DisplayName $r.Name -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
        New-NetFirewallRule -DisplayName $r.Name -Direction Inbound -Action Allow -Protocol $r.Proto `
            -LocalPort ($r.Ports -split ',') -Profile Domain, Private -Description $r.Desc | Out-Null
        Ok "$($r.Name)  $($r.Proto)/$($r.Ports)"
    }
} else {
    Step '5/7 跳过防火墙（-SkipFirewall）'
}

# ---------------------------------------------------------------- 7. 启动
Step '6/7 启动三个服务'
foreach ($n in @("$TaskPrefix-hbbs", "$TaskPrefix-hbbr", "$TaskPrefix-Account")) {
    Start-ScheduledTask -TaskName $n
    Start-Sleep -Milliseconds 400
}
Start-ScheduledTask -TaskName "$TaskPrefix-Watchdog"
# 等端口起来（最多 20 秒）
$want = @{ '21115' = 'hbbs'; '21116' = 'hbbs'; '21117' = 'hbbr'; '5180' = '账号服务' }
$deadline = (Get-Date).AddSeconds(20)
do {
    Start-Sleep -Seconds 2
    $listen = (Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue).LocalPort
    $missing = $want.Keys | Where-Object { $listen -notcontains [int]$_ }
} while ($missing -and (Get-Date) -lt $deadline)

foreach ($p in $want.Keys) {
    if ($listen -contains [int]$p) { Ok "端口 $p 已监听（$($want[$p])）" }
    else { Warn "端口 $p 还没起来（$($want[$p])）—— 稍等 1 分钟，或看 $InstallDir\logs" }
}

# ---------------------------------------------------------------- 8. 结果
Step '7/7 完成'
$hasAdmin = $false
$db = Join-Path $dataDir 'lanrc.db'
if (Test-Path $db) {
    $size = (Get-Item $db).Length
    if ($size -gt 4096) { $hasAdmin = $true }
}
Write-Host ''
Write-Host '  服务器已就绪，请把下面两行抄给「客户端」安装时用：' -ForegroundColor White
Write-Host "    服务器地址：$ServerIP" -ForegroundColor Green
Write-Host "    服务器公钥：$pubKey" -ForegroundColor Green
Write-Host ''
Write-Host "  管理后台（浏览器打开）：http://${ServerIP}:5180/admin" -ForegroundColor Gray
if (-not $hasAdmin) {
    Write-Host '  还没有管理账号 —— 请运行同目录的「创建管理账号.cmd」（第一个账号自动是管理员）' -ForegroundColor Yellow
}
Write-Host ''
Write-Host "  日志目录：$InstallDir\logs" -ForegroundColor Gray
Write-Host '  开机后会自动启动；若某次没起来，看门狗每 5 分钟会自动补启动。' -ForegroundColor Gray
