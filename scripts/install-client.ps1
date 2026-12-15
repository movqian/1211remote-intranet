<#
1211Remote 客户端部署（替代已删除的 MSI）

做六件事：
  1. 停掉正在运行的服务 / 托盘 / 主程序，避免文件被占用
  2. 把构建产物镜像到 C:\Program Files\1211Remote
  3. 写 InstallState 注册表（首页「版本过低」卡片靠 BuildDate 判断）
  4. 注册并启动 1211Remote 服务；托盘自启动项由服务安装逻辑写入
     %PROGRAMDATA%\Microsoft\Windows\Start Menu\Programs\Startup\1211Remote Tray.lnk
  5. 桌面 / 公共桌面 / 开始菜单建「1211远程」快捷方式
  6. 注册「设置 → 应用」里的卸载项，入口是静默启动器 uninstall-1211remote.exe
     （见 apply-uninstall-entry.ps1；必须放在最后，否则会被 --install-service 覆盖回
     会闪黑窗的「exe --uninstall」）

用法（管理员 PowerShell）：
  powershell -ExecutionPolicy Bypass -File scripts\install-client.ps1
  powershell -ExecutionPolicy Bypass -File scripts\install-client.ps1 -Source <构建目录> -BuildDate "2026-12-13 12:45"

卸载：scripts\uninstall-client.ps1
#>
param(
    [string]$Source = "C:\Users\Administrator\WorkBuddy\2026-12-11-14-10-10\src\flutter\build\windows\x64\runner\Release",
    [string]$Target = "$env:ProgramFiles\1211Remote",
    [string]$BuildDate = ""
)
$ErrorActionPreference = 'Stop'
$appName = '1211Remote'
$serviceName = '1211Remote'
$exeTarget = Join-Path $Target "$appName.exe"

function Assert-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw "需要管理员权限：右键 PowerShell 以管理员身份运行，然后重新执行本脚本。"
    }
}

Assert-Admin

if (-not (Test-Path (Join-Path $Source "$appName.exe"))) {
    throw "构建目录缺少 $appName.exe：$Source（先跑 scripts\rebuild-app.cmd）"
}
if (-not $BuildDate) {
    $versionRs = Join-Path $PSScriptRoot '..\src\src\version.rs'
    if (Test-Path $versionRs) {
        $m = Select-String -Path $versionRs -Pattern 'BUILD_DATE:\s*&str\s*=\s*"([^"]+)"'
        if ($m) { $BuildDate = $m.Matches[0].Groups[1].Value }
    }
    if (-not $BuildDate) { throw "无法从 src\src\version.rs 读出 BUILD_DATE，请用 -BuildDate 显式指定（必须与 DLL 内常量逐字符一致）。" }
}

Write-Host "[1/6] 停止服务与进程" -ForegroundColor Cyan
if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
    Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
}
Get-Process -Name $appName -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2

Write-Host "[2/6] 同步文件到 $Target" -ForegroundColor Cyan
robocopy $Source $Target /MIR /COPY:DAT /DCOPY:DAT /NFL /NDL /NJH /NJS /R:1 /W:1 | Out-Null
# robocopy: 0-7 都算成功（8 以上才是失败）
if ($LASTEXITCODE -ge 8) { throw "robocopy 失败，exit=$LASTEXITCODE" }
$fileCount = (Get-ChildItem $Target -Recurse -File | Measure-Object).Count
Write-Host "  已同步 $fileCount 个文件"

Write-Host "[3/6] 写 InstallState 注册表（BuildDate=$BuildDate）" -ForegroundColor Cyan
$key = "HKLM:\Software\$appName\InstallState\$appName"
New-Item -Path $key -Force | Out-Null
Set-ItemProperty -Path $key -Name 'InstallLocation' -Value $Target
Set-ItemProperty -Path $key -Name 'Version' -Value '1.5.5.0'
Set-ItemProperty -Path $key -Name 'BuildDate' -Value $BuildDate

Write-Host "[4/6] 注册/启动服务" -ForegroundColor Cyan
if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
    Start-Service -Name $serviceName
} else {
    # 优先用客户端自带的安装入口：注册服务 + 写托盘自启动项 + 装远程打印机。
    # 它内部用 BAT 调 sc.exe，在个别受限环境（安全策略禁 sc.exe）会失败——
    # 所以这里不等它返回，只轮询服务是否出现，超时再用 SCM 直接创建，安装流程不会被打断。
    try {
        Start-Process -FilePath $exeTarget -ArgumentList '--install-service' -WindowStyle Hidden -ErrorAction Stop | Out-Null
    } catch {
        Write-Host "  --install-service 启动失败：$($_.Exception.Message)" -ForegroundColor Yellow
    }
    $deadline = (Get-Date).AddSeconds(25)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
        if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) { break }
    }
    if (-not (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
        Write-Host "  --install-service 未注册服务，改用 SCM 直接创建" -ForegroundColor Yellow
        New-Service -Name $serviceName -DisplayName $appName -BinaryPathName ('"' + $exeTarget + '" --service') -StartupType Automatic -Description '1211Remote background service'
        Start-Service -Name $serviceName
    } else {
        Write-Host "  客户端已注册服务"
    }
}
# --install-service 没跑成时，托盘自启项自己补一个（它本来由客户端安装逻辑写）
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
        Write-Host "  已补写托盘自启项 $trayLnk"
    } catch {
        Write-Host "  托盘自启项写入失败：$($_.Exception.Message)" -ForegroundColor Yellow
    }
}

Write-Host "[5/6] 创建桌面 / 开始菜单快捷方式" -ForegroundColor Cyan
$shortcutScript = Join-Path $PSScriptRoot 'create-shortcuts.ps1'
if (Test-Path $shortcutScript) {
    try { & $shortcutScript -Target $Target } catch { Write-Host "  跳过：$($_.Exception.Message)" -ForegroundColor Yellow }
}

# 卸载入口必须是最后一步：客户端自己的 --install-service 会把 UninstallString
# 改回「exe --uninstall」，那条路会弹一个命令行黑窗，必须在它之后覆盖回来。
Write-Host "[6/6] 注册应用列表卸载项（静默卸载 + 完成弹窗）" -ForegroundColor Cyan
$uninstallEntryScript = Join-Path $PSScriptRoot 'apply-uninstall-entry.ps1'
if (Test-Path $uninstallEntryScript) {
    & $uninstallEntryScript -Target $Target -AppName $appName -DisplayName '1211远程'
} else {
    Write-Host "  缺少 $uninstallEntryScript，卸载入口未注册" -ForegroundColor Yellow
}

Start-Sleep -Seconds 3
$svc = Get-Service -Name $serviceName
Write-Host ""
Write-Host "完成：" -ForegroundColor Green
Write-Host "  服务     $($svc.Name) = $($svc.Status) / $($svc.StartType)"
Write-Host "  主程序   $exeTarget"
$trayLnk = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Startup\$appName Tray.lnk"
Write-Host "  托盘自启 $trayLnk = $(Test-Path $trayLnk)"
$desktopLnk = Join-Path (Join-Path $env:PUBLIC 'Desktop') '1211远程.lnk'
if (-not (Test-Path $desktopLnk)) { $desktopLnk = Join-Path (Join-Path $env:USERPROFILE 'Desktop') '1211远程.lnk' }
Write-Host "  桌面快捷 $desktopLnk = $(Test-Path $desktopLnk)"
Write-Host "  现在可以启动主程序：Start-Process '$exeTarget'"
