<#
  把「静默卸载」入口注册到「设置 → 应用」（安装包内置版）

  两个文件都在安装目录里（由 app\ 一并复制过去）：
    uninstall-1211remote.exe   无窗口启动器（GUI 子系统，不弹黑窗，自动提权）
    uninstall-1211remote.ps1   真正干活的脚本（结束时弹「谢谢使用！」）

  注册两处：
    HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\1211Remote
    开始菜单「卸载 1211远程.lnk」

  为什么必须放最后：客户端自己的 --install-service 会把 UninstallString 改回
  「exe --uninstall」，那条路会闪一个命令行黑窗，必须在它之后覆盖回来。

  用法（管理员）：
    powershell -ExecutionPolicy Bypass -File apply-uninstall-entry.ps1
#>
param(
    [string]$Target = "$env:ProgramFiles\1211Remote",
    [string]$AppName = '1211Remote',
    [string]$DisplayName = '1211远程',
    [string]$Launcher = '',
    [switch]$SkipShortcut
)
$ErrorActionPreference = 'Stop'
$exeTarget = Join-Path $Target "$AppName.exe"
$launcherName = 'uninstall-1211remote.exe'
$scriptName = 'uninstall-1211remote.ps1'

if (-not $Launcher) { $Launcher = Join-Path $Target $launcherName }
if (-not (Test-Path $Launcher)) {
    # 兜底：安装包里也带了一份
    $alt = Join-Path $PSScriptRoot "app\$launcherName"
    if (Test-Path $alt) { $Launcher = $alt } else {
        Write-Host "  [!] 找不到 $launcherName，卸载入口未注册（不影响使用）" -ForegroundColor Yellow
        return
    }
}
if (-not (Test-Path (Join-Path $Target $scriptName)) -and (Test-Path (Join-Path $PSScriptRoot "app\$scriptName"))) {
    Copy-Item (Join-Path $PSScriptRoot "app\$scriptName") (Join-Path $Target $scriptName) -Force
}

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
Set-ItemProperty -Path $uninstallKey -Name 'DisplayVersion' -Value '1.5.9'
Set-ItemProperty -Path $uninstallKey -Name 'Publisher' -Value $AppName
Set-ItemProperty -Path $uninstallKey -Name 'DisplayIcon' -Value $exeTarget
Set-ItemProperty -Path $uninstallKey -Name 'InstallLocation' -Value $Target
Set-ItemProperty -Path $uninstallKey -Name 'InstallDate' -Value (Get-Date -Format 'yyyyMMdd')
Set-ItemProperty -Path $uninstallKey -Name 'EstimatedSize' -Value $sizeKb -Type DWord
Set-ItemProperty -Path $uninstallKey -Name 'UninstallString' -Value $uninstallCmd
Set-ItemProperty -Path $uninstallKey -Name 'QuietUninstallString' -Value $uninstallCmd
Set-ItemProperty -Path $uninstallKey -Name 'NoModify' -Value 1 -Type DWord
Set-ItemProperty -Path $uninstallKey -Name 'NoRepair' -Value 1 -Type DWord
Write-Host "  卸载入口 = $uninstallCmd" -ForegroundColor Green

if ($SkipShortcut) { return }

$startMenu = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'
$oldSm = Join-Path $startMenu "Uninstall $AppName.lnk"
$newSm = Join-Path $startMenu "卸载 $DisplayName.lnk"
# 客户端 --install-service 会建一个英文文件夹，里面那条「Uninstall 1211Remote.lnk」
# 指向会闪黑窗的「exe --uninstall」，整个文件夹清掉（内容与顶层快捷方式重复）
$legacyFolder = Join-Path $startMenu $AppName
if (Test-Path $legacyFolder) {
    Remove-Item $legacyFolder -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "  已清除旧的开始菜单文件夹" -ForegroundColor Gray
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
    Write-Host "  开始菜单卸载入口 $newSm" -ForegroundColor Green
} catch {
    Write-Host "  开始菜单卸载入口写入失败：$($_.Exception.Message)" -ForegroundColor Yellow
}
