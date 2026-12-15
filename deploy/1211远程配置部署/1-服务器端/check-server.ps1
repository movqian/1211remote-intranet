<#
  1211远程 —— 服务器状态自检

  一次看清：三个服务在不在跑、端口通不通、公钥是多少、日志有没有报错。
  出问题时先跑这个，把结果截图发给维护人员。

  用法：双击同目录的「检查服务器状态.cmd」
#>
param([string]$InstallDir = 'C:\ProgramData\1211Remote')

$ErrorActionPreference = 'Continue'
function Say($m, $c = 'Gray') { Write-Host $m -ForegroundColor $c }

Write-Host ''
Say '1211远程 · 服务器状态' 'White'
Write-Host ('-' * 56) -ForegroundColor DarkGray

# 1. 计划任务
Say '【1】后台任务' 'Cyan'
foreach ($n in @('1211Remote-hbbs', '1211Remote-hbbr', '1211Remote-Account', '1211Remote-Watchdog')) {
    $t = Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue
    if ($t) {
        $color = if ($t.State -eq 'Running') { 'Green' } else { 'Yellow' }
        Write-Host ("  {0,-24} {1}" -f $n, $t.State) -ForegroundColor $color
    } else {
        Write-Host ("  {0,-24} 未注册" -f $n) -ForegroundColor Red
    }
}

# 2. 端口
Write-Host ''
Say '【2】端口监听' 'Cyan'
$ports = @(
    @{ P = 21115; What = 'hbbs 信令 TCP' },
    @{ P = 21116; What = 'hbbs 信令 TCP+UDP' },
    @{ P = 21117; What = 'hbbr 中继' },
    @{ P = 21118; What = 'hbbs 网页信令' },
    @{ P = 21119; What = 'hbbr 网页中继' },
    @{ P = 5180;  What = '账号服务/管理后台' },
    @{ P = 21114; What = '账号服务（客户端接口）' }
)
$listen = (Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue).LocalPort
$udp = (Get-NetUDPEndpoint -ErrorAction SilentlyContinue).LocalPort
foreach ($x in $ports) {
    $ok = ($listen -contains $x.P) -or ($udp -contains $x.P)
    $mark = if ($ok) { 'OK  ' } else { '未监听' }
    $color = if ($ok) { 'Green' } else { 'Red' }
    Write-Host ("  {0,-6} {1,-26} {2}" -f $x.P, $x.What, $mark) -ForegroundColor $color
}

# 3. 地址与公钥
Write-Host ''
Say '【3】地址与公钥（客户端要用）' 'Cyan'
$route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object RouteMetric | Select-Object -First 1
$ip = ''
if ($route) {
    $ip = (Get-NetIPAddress -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Select-Object -First 1).IPAddress
}
if ($ip) { Write-Host "  服务器地址：$ip" -ForegroundColor Green } else { Write-Host '  服务器地址：没检测到' -ForegroundColor Red }
$pub = Join-Path $InstallDir 'hbbs\id_ed25519.pub'
if (Test-Path $pub) { Write-Host "  服务器公钥：$((Get-Content $pub -Raw).Trim())" -ForegroundColor Green }

# 4. 账号
Write-Host ''
Say '【4】账号服务' 'Cyan'
$db = Join-Path $InstallDir 'account\data\lanrc.db'
if (Test-Path $db) { Write-Host "  数据库：$db（$([math]::Round((Get-Item $db).Length/1KB,1)) KB）" }
else { Write-Host '  数据库：还没生成（服务可能没起来，或还没建账号）' -ForegroundColor Yellow }
try {
    $r = Invoke-WebRequest -Uri "http://127.0.0.1:5180/api/login-options" -UseBasicParsing -TimeoutSec 4
    Write-Host "  接口自测：HTTP $($r.StatusCode)（正常）" -ForegroundColor Green
} catch {
    Write-Host "  接口自测：失败 —— $($_.Exception.Message)" -ForegroundColor Yellow
}

# 5. 日志尾部
Write-Host ''
Say '【5】最近日志（最后 5 行）' 'Cyan'
foreach ($f in @('hbbs.log', 'hbbr.log', 'account.log')) {
    $p = Join-Path $InstallDir "logs\$f"
    Write-Host "  --- $f ---" -ForegroundColor DarkGray
    if (Test-Path $p) {
        Get-Content $p -Tail 5 | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkGray }
    } else {
        Write-Host '    （没有日志文件）' -ForegroundColor DarkGray
    }
}
Write-Host ''
Say '看不明白就把这一屏截图发给维护人员。' 'Gray'
