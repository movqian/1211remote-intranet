<#
  1211远程 —— 创建账号（服务器端）

  第一个创建的账号自动是管理员；之后创建的账号也能登录客户端、看到自己的设备。
  密码请用 8 位以上、字母+数字。

  用法：双击同目录的「创建管理账号.cmd」，或
    powershell -ExecutionPolicy Bypass -File create-account.ps1
#>
param(
    [string]$InstallDir = 'C:\ProgramData\1211Remote',
    [string]$User = '',
    [string]$Pass = ''
)

$ErrorActionPreference = 'Stop'
$node = Join-Path $InstallDir 'runtime\node.exe'
$acctDir = Join-Path $InstallDir 'account'

function Say($m, $c = 'Gray') { Write-Host $m -ForegroundColor $c }

if (-not (Test-Path $node)) {
    $node = (Get-Command node.exe -ErrorAction SilentlyContinue).Source
    if (-not $node) { throw "找不到 Node 运行时：$InstallDir\runtime\node.exe（先运行「一键安装服务器.cmd」）" }
}
if (-not (Test-Path (Join-Path $acctDir 'server.mjs'))) {
    throw "找不到 $acctDir\server.mjs（先运行「一键安装服务器.cmd」）"
}

Write-Host ''
Say '1211远程 · 创建账号' 'White'
Say '第一个账号会自动成为管理员。' 'DarkGray'

if (-not $User) { $User = Read-Host '请输入用户名（例如 admin）' }
$User = $User.Trim()
if (-not $User) { throw '用户名不能为空。' }

if (-not $Pass) {
    do {
        $secure = Read-Host '请输入密码（输入时不显示，至少 8 位）' -AsSecureString
        $Pass = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
            [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
        if ($Pass.Length -lt 8) { Say '  密码太短，请重新输入。' 'Yellow' }
    } while ($Pass.Length -lt 8)
}

Write-Host ''
Say "正在创建账号 $User ..." 'DarkGray'
Push-Location $acctDir
try {
    & $node 'server.mjs' 'create-user' $User $Pass 'admin' 2>&1 | ForEach-Object { Write-Host "  $_" }
    $code = $LASTEXITCODE
} finally {
    Pop-Location
}

if ($code -ne 0) {
    Write-Host ''
    Say '创建失败。常见原因：这个用户名已经存在（换一个），或服务没装好。' 'Yellow'
    Say '如果提示用户名重复，说明之前已经建过，直接用原账号登录即可。' 'Yellow'
    exit 1
}

Write-Host ''
Say '创建成功！现在可以用这个账号登录客户端了：' 'Green'
Say "  在客户端左栏点「Login」，填用户名 $User 和刚才的密码" 'Gray'
Say "  管理后台：浏览器打开 http://本机IP:5180/admin" 'Gray'
