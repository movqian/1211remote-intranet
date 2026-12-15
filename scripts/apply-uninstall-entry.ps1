<#
把「静默卸载」入口装进已安装目录，并注册到「设置 → 应用」。

两个文件 + 两处注册：
  uninstall-1211remote.exe   无窗口启动器（GUI 子系统，清单 requireAdministrator）
  uninstall-1211remote.ps1   真正干活的脚本（隐藏 PowerShell 跑，结束时弹「卸载完成」）
  注册表 .\Uninstall\1211Remote   → UninstallString 指向启动器
  开始菜单「卸载 1211远程.lnk」  → 指向启动器

为什么要启动器：让系统卸载入口直接跑 powershell.exe 会闪一个黑窗；wscript / mshta
这类中间宿主在部分机器上被安全策略禁用。自己这个 GUI 子系统的 exe 不建控制台，
再用 CREATE_NO_WINDOW 拉起 PowerShell，全程零窗口。

用法（管理员）：
  powershell -ExecutionPolicy Bypass -File scripts\apply-uninstall-entry.ps1
#>
param(
    [string]$Target = "$env:ProgramFiles\1211Remote",
    [string]$AppName = '1211Remote',
    [string]$DisplayName = '1211远程',
    [string]$Launcher = "",
    [switch]$SkipShortcut
)
$ErrorActionPreference = 'Stop'
$exeTarget = Join-Path $Target "$AppName.exe"
$launcherName = 'uninstall-1211remote.exe'
$scriptName = 'uninstall-1211remote.ps1'

if (-not $Launcher) {
    $candidate = Join-Path (Join-Path $PSScriptRoot '..\deploy') $launcherName
    if (Test-Path $candidate) { $Launcher = $candidate }
    elseif (Test-Path (Join-Path $Target $launcherName)) { $Launcher = Join-Path $Target $launcherName }
}
if (-not $Launcher -or -not (Test-Path $Launcher)) {
    throw "找不到 $launcherName。先编译：scripts\build-uninstall-launcher.cmd，或用 -Launcher 指定路径"
}

Copy-Item $Launcher (Join-Path $Target $launcherName) -Force
Copy-Item (Join-Path $PSScriptRoot $scriptName) (Join-Path $Target $scriptName) -Force
# 旧方案（wscript 启动）的残留 + 客户端 --install-service 放的英文卸载快捷方式
foreach ($old in @((Join-Path $Target 'uninstall-1211remote.vbs'), (Join-Path $Target "Uninstall $AppName.lnk"))) {
    if (Test-Path $old) { Remove-Item $old -Force -ErrorAction SilentlyContinue }
}

$launcherTarget = Join-Path $Target $launcherName
$uninstallCmd = '"' + $launcherTarget + '"'

$uninstallKey = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$AppName"
New-Item -Path $uninstallKey -Force | Out-Null
$sizeKb = [int](((Get-ChildItem $Target -Recurse -File | Measure-Object -Property Length -Sum).Sum) / 1KB)
Set-ItemProperty -Path $uninstallKey -Name 'DisplayName' -Value $DisplayName
Set-ItemProperty -Path $uninstallKey -Name 'DisplayVersion' -Value '1.5.5'
Set-ItemProperty -Path $uninstallKey -Name 'Publisher' -Value $AppName
Set-ItemProperty -Path $uninstallKey -Name 'DisplayIcon' -Value $exeTarget
Set-ItemProperty -Path $uninstallKey -Name 'InstallLocation' -Value $Target
Set-ItemProperty -Path $uninstallKey -Name 'InstallDate' -Value (Get-Date -Format 'yyyyMMdd')
Set-ItemProperty -Path $uninstallKey -Name 'EstimatedSize' -Value $sizeKb -Type DWord
Set-ItemProperty -Path $uninstallKey -Name 'UninstallString' -Value $uninstallCmd
Set-ItemProperty -Path $uninstallKey -Name 'QuietUninstallString' -Value $uninstallCmd
Set-ItemProperty -Path $uninstallKey -Name 'NoModify' -Value 1 -Type DWord
Set-ItemProperty -Path $uninstallKey -Name 'NoRepair' -Value 1 -Type DWord
Write-Host "  卸载入口 = $uninstallCmd"

if ($SkipShortcut) { return }

$startMenu = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'
$oldSm = Join-Path $startMenu "Uninstall $AppName.lnk"
$newSm = Join-Path $startMenu "卸载 $DisplayName.lnk"
# 客户端 --install-service 会建一个英文文件夹，里面那条「Uninstall 1211Remote.lnk」
# 指向会闪黑窗的「exe --uninstall」，直接整个文件夹清掉（内容与顶层快捷方式重复）
$legacyFolder = Join-Path $startMenu $AppName
if (Test-Path $legacyFolder) {
    Remove-Item $legacyFolder -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "  已清除旧的开始菜单文件夹 $legacyFolder"
}
try {
    if (Test-Path $oldSm) { Remove-Item $oldSm -Force -ErrorAction SilentlyContinue }
    if (Test-Path $newSm) { Remove-Item $newSm -Force -ErrorAction SilentlyContinue }
    $shell = New-Object -ComObject WScript.Shell
    $lnk = $shell.CreateShortcut($newSm)
    $lnk.TargetPath = $launcherTarget
    $lnk.WorkingDirectory = $Target
    $lnk.IconLocation = "$exeTarget,0"
    $lnk.Description = "卸载 $DisplayName"
    $lnk.Save()
    Write-Host "  开始菜单卸载入口 $newSm"
} catch {
    Write-Host "  开始菜单卸载入口写入失败：$($_.Exception.Message)" -ForegroundColor Yellow
}
