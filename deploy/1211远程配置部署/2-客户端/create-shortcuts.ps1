<#
为已安装的 1211Remote 创建「一个」桌面快捷方式 + 开始菜单快捷方式。

为什么需要：安装只往 Startup 里放了一个「1211Remote Tray.lnk」，桌面上什么都没有。
用户在托盘点「退出」之后（服务停、窗口关、托盘退），机器上就再也没有点得动的入口了，
只能自己去 C:\Program Files\1211Remote 找 exe。

桌面只放一个图标：公共桌面（%PUBLIC%\Desktop）优先 —— 它对所有用户可见，
也不会出现「用户桌面一个 + 公共桌面一个」的两份重复。上一次装出来的
用户桌面副本会被删掉。

用法（管理员）：
  powershell -ExecutionPolicy Bypass -File scripts\create-shortcuts.ps1
  powershell -ExecutionPolicy Bypass -File scripts\create-shortcuts.ps1 -Name "1211远程"
#>
param(
    [string]$Target = "$env:ProgramFiles\1211Remote",
    [string]$Name = "1211远程"
)
$ErrorActionPreference = 'Stop'
$exe = Join-Path $Target '1211Remote.exe'
if (-not (Test-Path $exe)) { throw "找不到 $exe（先跑 scripts\install-client.ps1）" }

$shell = New-Object -ComObject WScript.Shell

# 桌面：只保留公共桌面这一份，用户桌面的同名/英文名副本一律清掉
$publicDesktop = if ($env:PUBLIC) { Join-Path $env:PUBLIC 'Desktop' } else { "" }
$userDesktop = Join-Path $env:USERPROFILE 'Desktop'
foreach ($stale in @(
        (Join-Path $userDesktop "$Name.lnk"),
        (Join-Path $userDesktop '1211Remote.lnk'),
        (Join-Path $publicDesktop '1211Remote.lnk'))) {
    if ($stale -and (Test-Path $stale)) {
        Remove-Item $stale -Force -ErrorAction SilentlyContinue
        Write-Host "  已移除多余桌面图标 $stale"
    }
}

$targets = @()
if ($publicDesktop -and (Test-Path $publicDesktop)) { $targets += $publicDesktop }
elseif (Test-Path $userDesktop) { $targets += $userDesktop }   # 没有公共桌面时退回用户桌面
$targets += (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs')

$made = 0
foreach ($dir in $targets) {
    if (-not (Test-Path $dir)) { continue }
    $lnkPath = Join-Path $dir "$Name.lnk"
    try {
        $lnk = $shell.CreateShortcut($lnkPath)
        $lnk.TargetPath = $exe
        $lnk.WorkingDirectory = $Target
        $lnk.IconLocation = "$exe,0"
        $lnk.Description = "1211远程"
        $lnk.Save()
        Write-Host "  已创建 $lnkPath"
        $made++
    } catch {
        Write-Host "  跳过 $lnkPath：$($_.Exception.Message)" -ForegroundColor Yellow
    }
}
Write-Host "共创建 $made 个快捷方式（桌面 1 个 + 开始菜单 1 个）" -ForegroundColor Green
