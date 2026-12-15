<#
  1211Remote 客户端部署（安装包内置版）

  做七件事：
    1. 停掉正在运行的服务 / 托盘 / 主程序，避免文件被占用
    2. 把本目录 app\ 里的程序镜像到 C:\Program Files\1211Remote
    3. 写 InstallState 注册表（首页「版本过低」判断靠 BuildDate）
    4. 注册并启动 1211Remote 服务（开机自启、无人登录也能被控）
    5. 建桌面快捷方式（公共桌面 1 个）+ 开始菜单「1211远程」「卸载 1211远程」
    6. 注册「设置 → 应用」里的卸载项（静默卸载，结束时弹「谢谢使用！」）
    7. 把客户端指向我们的服务器（写服务器地址 + 公钥）

  用法（管理员）：
    powershell -ExecutionPolicy Bypass -File install-client.ps1
    powershell -ExecutionPolicy Bypass -File install-client.ps1 -Server 192.0.2.1
    powershell -ExecutionPolicy Bypass -File install-client.ps1 -SkipServerConfig   # 不写服务器地址
#>
param(
    [string]$Source = (Join-Path $PSScriptRoot 'app'),
    [string]$Target = "$env:ProgramFiles\1211Remote",
    [string]$BuildDate = '',
    [string]$Server = '',
    [string]$Key = '',
    [switch]$SkipServerConfig,
    [switch]$NoLaunch
)
$ErrorActionPreference = 'Stop'
$appName = '1211Remote'
$serviceName = '1211Remote'
$exeTarget = Join-Path $Target "$appName.exe"

function Step($m) { Write-Host "`n[$m]" -ForegroundColor Cyan }
function Ok($m) { Write-Host "  $m" -ForegroundColor Green }
function Warn($m) { Write-Host "  $m" -ForegroundColor Yellow }

function Assert-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw '需要管理员权限：请运行同目录的「一键安装客户端.cmd」。'
    }
}

Assert-Admin

if (-not (Test-Path (Join-Path $Source "$appName.exe"))) {
    throw "安装包不完整：$Source 里没有 $appName.exe"
}
if (-not $BuildDate) {
    $bdFile = Join-Path $PSScriptRoot 'builddate.txt'
    if (Test-Path $bdFile) { $BuildDate = (Get-Content $bdFile -Raw).Trim() }
}
if (-not $BuildDate) { throw '缺少 builddate.txt（安装包不完整）。' }

Step '1/7 停止正在运行的程序'
Get-ScheduledTask -TaskName '1211Remote*' -ErrorAction SilentlyContinue | Stop-ScheduledTask -ErrorAction SilentlyContinue
if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
    Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
}
Get-Process -Name $appName -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
Ok '已停止'

Step "2/7 复制文件到 $Target"
robocopy $Source $Target /MIR /COPY:DAT /DCOPY:DAT /NFL /NDL /NJH /NJS /R:1 /W:1 | Out-Null
if ($LASTEXITCODE -ge 8) { throw "复制文件失败（robocopy exit=$LASTEXITCODE）" }
$fileCount = (Get-ChildItem $Target -Recurse -File | Measure-Object).Count
Ok "已复制 $fileCount 个文件"

Step '3/7 写入版本信息'
$key = "HKLM:\Software\$appName\InstallState\$appName"
New-Item -Path $key -Force | Out-Null
Set-ItemProperty -Path $key -Name 'InstallLocation' -Value $Target
Set-ItemProperty -Path $key -Name 'Version' -Value '1.5.5.0'
Set-ItemProperty -Path $key -Name 'BuildDate' -Value $BuildDate
Ok "BuildDate = $BuildDate"

Step '4/7 注册并启动后台服务'
if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
    Start-Service -Name $serviceName
} else {
    try {
        Start-Process -FilePath $exeTarget -ArgumentList '--install-service' -WindowStyle Hidden -ErrorAction Stop | Out-Null
    } catch {
        Warn "客户端自带的 --install-service 启动失败：$($_.Exception.Message)"
    }
    $deadline = (Get-Date).AddSeconds(25)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
        if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) { break }
    }
    if (-not (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
        Warn '改用系统接口直接创建服务'
        New-Service -Name $serviceName -DisplayName $appName `
            -BinaryPathName ('"' + $exeTarget + '" --service') `
            -StartupType Automatic -Description '1211Remote background service' | Out-Null
        Start-Service -Name $serviceName
    } else {
        Ok '客户端已注册服务'
    }
}
# 托盘自启项（客户端自己的安装逻辑会写，没写成时补一个）
$trayLnk = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Startup\$appName Tray.lnk"
if (-not (Test-Path $trayLnk)) {
    try {
        $shell = New-Object -ComObject WScript.Shell
        $lnk = $shell.CreateShortcut($trayLnk)
        $lnk.TargetPath = $exeTarget
        $lnk.Arguments = '--tray'
        $lnk.WorkingDirectory = $Target
        $lnk.IconLocation = "$exeTarget,0"
        $lnk.Save()
        Ok '已补写托盘自启项'
    } catch {
        Warn "托盘自启项写入失败：$($_.Exception.Message)"
    }
}

Step '5/7 创建快捷方式（桌面 1 个 + 开始菜单）'
$shortcutScript = Join-Path $PSScriptRoot 'create-shortcuts.ps1'
if (Test-Path $shortcutScript) {
    try { & $shortcutScript -Target $Target } catch { Warn "跳过：$($_.Exception.Message)" }
} else {
    Warn '缺少 create-shortcuts.ps1'
}

# 卸载入口必须最后写：客户端自己的 --install-service 会把 UninstallString
# 改回「exe --uninstall」（会闪黑窗），必须在它之后覆盖回来。
Step '6/7 注册卸载入口（静默卸载 + 结束弹窗）'
$uninstallEntry = Join-Path $PSScriptRoot 'apply-uninstall-entry.ps1'
if (Test-Path $uninstallEntry) {
    & $uninstallEntry -Target $Target -AppName $appName -DisplayName '1211远程'
} else {
    Warn '缺少 apply-uninstall-entry.ps1'
}

if ($SkipServerConfig) {
    Step '7/7 跳过服务器地址设置（-SkipServerConfig）'
} else {
    Step '7/7 设置服务器地址'
    $setServer = Join-Path $PSScriptRoot 'set-server.ps1'
    if (Test-Path $setServer) {
        & $setServer -Server $Server -Key $Key -NoRestart
    } else {
        Warn '缺少 set-server.ps1，客户端会连官方服务器'
    }
}

Start-Sleep -Seconds 2
$svc = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
$pubDesktop = Join-Path (Join-Path $env:PUBLIC 'Desktop') '1211远程.lnk'

Write-Host ''
Write-Host '============================== 安装完成 ==============================' -ForegroundColor Green
Write-Host "  后台服务   $serviceName = $($svc.Status) / $($svc.StartType)"
Write-Host "  主程序     $exeTarget"
Write-Host "  桌面图标   $pubDesktop  $(Test-Path $pubDesktop)"
Write-Host '  卸载方式   设置 → 应用 → 1211远程 → 卸载（或开始菜单「卸载 1211远程」）'
Write-Host '=====================================================================' -ForegroundColor Green
Write-Host ''

if (-not $NoLaunch) {
    Write-Host '  正在打开客户端...' -ForegroundColor Gray
    Start-Process -FilePath $exeTarget | Out-Null
}
