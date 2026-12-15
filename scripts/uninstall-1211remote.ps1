<#
1211远程 卸载程序（独立版 · 静默 · 全清）

「设置 → 应用 → 1211远程 → 卸载」调的是 uninstall-1211remote.exe，
由它用隐藏窗口的 PowerShell 跑本脚本：
  * 全程没有控制台 / PowerShell 黑窗
  * 结束只弹一个「谢谢使用！」提示框
  * 日志写到 %TEMP%\1211remote-uninstall.log

做六件事，默认什么都不留：
  1. 停服务、结束托盘 / 主程序 / 后台进程
  2. 删除 1211Remote 服务（sc.exe 不行就走 WMI）
  3. 删除桌面 / 开始菜单 / 启动项快捷方式，以及旧的英文开始菜单文件夹
  4. 删注册表：卸载项（应用和功能里那条）与安装状态
  5. 删用户配置与缓存（%APPDATA%\%app%、%LOCALAPPDATA%\%app%）+ 客户端防火墙规则
  6. 删 C:\Program Files\1211Remote（延迟 2 秒，删完再校验一次）

- 默认连配置一起删（设备 ID、设置、信任设备都会没）；想留着调试用 -KeepConfig。
- -NoUi 跳过弹窗（脚本/自动化用），-UiTimeout 20 让弹窗 20 秒后自动关。
#>
param(
    [string]$Target = "$env:ProgramFiles\1211Remote",
    [switch]$KeepConfig,
    [switch]$NoUi,
    [int]$UiTimeout = 0
)
$ErrorActionPreference = 'Continue'
$appName = '1211Remote'
$displayName = '1211远程'
$serviceName = '1211Remote'
$configDirs = @((Join-Path $env:APPDATA $appName), (Join-Path $env:LOCALAPPDATA $appName))

# 卸载过程记一份日志，出问题时能查（%TEMP%\1211remote-uninstall.log）
$logDir = if ($env:TEMP) { $env:TEMP } else { $env:ProgramData }
$logFile = Join-Path $logDir '1211remote-uninstall.log'
try { Start-Transcript -Path $logFile -Force | Out-Null } catch { }

function Show-Popup {
    param([string]$Text, [string]$Title = $displayName, [int]$Icon = 64, [int]$Seconds = 0)
    if ($NoUi) { return }
    try {
        # 不依赖 WinForms：WScript.Shell.Popup 任何 Windows 都有
        $shell = New-Object -ComObject WScript.Shell
        [void]$shell.Popup($Text, $Seconds, $Title, $Icon)
        return
    } catch { }
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        [void][System.Windows.Forms.MessageBox]::Show($Text, $Title)
    } catch { }
}

Write-Host "==== 卸载 $displayName ===="
Write-Host "Target=$Target  KeepConfig=$KeepConfig  User=$env:USERNAME"

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    # 静默自提权：新进程窗口同样隐藏，用户只会看到 UAC 授权框
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argList = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $PSCommandPath + '" -Target "' + $Target + '"'
    if ($KeepConfig) { $argList += ' -KeepConfig' }
    if ($NoUi) { $argList += ' -NoUi' }
    $argList += ' -UiTimeout ' + $UiTimeout
    Write-Host "非管理员，静默提权：$argList"
    try {
        Start-Process -FilePath $ps -ArgumentList $argList -Verb RunAs -WindowStyle Hidden -ErrorAction Stop | Out-Null
    } catch {
        Write-Host "提权被取消：$($_.Exception.Message)"
        Show-Popup "已取消卸载，$displayName 没有任何改动。" $displayName 48
    }
    try { Stop-Transcript | Out-Null } catch { }
    return
}

$problems = New-Object System.Collections.ArrayList

Write-Host "[1/6] 停止服务与进程"
if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
    Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 40; $i++) {
        if (-not (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) -or
            (Get-Service -Name $serviceName -ErrorAction SilentlyContinue).Status -eq 'Stopped') { break }
        Start-Sleep -Milliseconds 250
    }
}
Get-Process -Name $appName -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 1

Write-Host "[2/6] 删除服务"
if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
    $sc = Join-Path $env:SystemRoot 'System32\sc.exe'
    & $sc delete $serviceName | Out-Null
    Start-Sleep -Milliseconds 800
    if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
        # sc.exe 被策略禁用 / 失败时走 WMI 删除，不需要外部程序
        try {
            Get-CimInstance -ClassName Win32_Service -Filter "Name='$serviceName'" -ErrorAction Stop |
                Invoke-CimMethod -MethodName Delete -ErrorAction Stop | Out-Null
            Write-Host "  已用 WMI 删除服务"
            Start-Sleep -Milliseconds 800
        } catch {
            Write-Host "  WMI 删除服务失败：$($_.Exception.Message)"
        }
    }
    if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
        Write-Host "  服务仍存在"
        [void]$problems.Add("后台服务 $serviceName 未能删除，请重启电脑后再试，或在管理员命令提示符执行：sc delete $serviceName")
    }
}

Write-Host "[3/6] 删除快捷方式"
$startMenu = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'
$shortcuts = @(
    (Join-Path $startMenu "Startup\$appName Tray.lnk"),
    (Join-Path $env:USERPROFILE "Desktop\$displayName.lnk"),
    (Join-Path $env:PUBLIC "Desktop\$displayName.lnk"),
    (Join-Path $env:USERPROFILE "Desktop\$appName.lnk"),
    (Join-Path $env:PUBLIC "Desktop\$appName.lnk"),
    (Join-Path $startMenu "$displayName.lnk"),
    (Join-Path $startMenu "$appName.lnk"),
    (Join-Path $startMenu "卸载 $displayName.lnk"),
    (Join-Path $startMenu "Uninstall $appName.lnk"),
    (Join-Path $Target "Uninstall $appName.lnk")
)
foreach ($lnk in $shortcuts) {
    if ($lnk -and (Test-Path $lnk)) {
        Remove-Item $lnk -Force -ErrorAction SilentlyContinue
        Write-Host "  已删除 $lnk"
    }
}
# 客户端 --install-service 建的那个英文文件夹（里面有指向「exe --uninstall」的旧卸载项）
$legacyFolder = Join-Path $startMenu $appName
if (Test-Path $legacyFolder) {
    Remove-Item $legacyFolder -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "  已删除旧开始菜单文件夹 $legacyFolder"
}

Write-Host "[4/6] 删除注册表项"
$uninstallKey = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$appName"
if (Test-Path $uninstallKey) {
    Remove-Item $uninstallKey -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path $uninstallKey) {
        Write-Host "  卸载项仍存在"
        [void]$problems.Add("应用列表条目未能删除（$uninstallKey）")
    }
}
Remove-Item "HKLM:\Software\$appName" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item "HKCU:\Software\$appName" -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "  已删除卸载项与安装状态"

Write-Host "[5/6] 删除用户配置 / 缓存与防火墙规则"
if ($KeepConfig) {
    Write-Host "  -KeepConfig：保留 $env:APPDATA\$appName 与 $env:LOCALAPPDATA\$appName"
} else {
    foreach ($dir in $configDirs) {
        if (Test-Path $dir) {
            Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
            if (Test-Path $dir) {
                Write-Host "  仍有残留 $dir"
                [void]$problems.Add("目录 $dir 未能完全删除")
            } else {
                Write-Host "  已删除 $dir"
            }
        }
    }
}
# 只删挂在客户端 exe 上的规则；服务端那套（hbbs / hbbr / account，程序路径为 Any）不能动
try {
    $clientRoots = @($Target, (Join-Path $env:LOCALAPPDATA $appName)) | ForEach-Object { $_.TrimEnd('\') }
    $removedRules = 0
    Get-NetFirewallRule -ErrorAction Stop | Where-Object { $_.DisplayName -like "*$appName*" -or $_.DisplayName -like '*1211remote*' } | ForEach-Object {
        $rule = $_
        $prog = ($rule | Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue).Program
        if (-not $prog -or $prog -eq 'Any') { return }
        foreach ($root in $clientRoots) {
            if ($prog.ToLower().StartsWith($root.ToLower())) {
                Remove-NetFirewallRule -Name $rule.Name -ErrorAction SilentlyContinue
                $removedRules++
                break
            }
        }
    }
    Write-Host "  已删除 $removedRules 条客户端防火墙规则"
} catch {
    Write-Host "  清理防火墙规则失败：$($_.Exception.Message)"
}

Write-Host "[6/6] 删除程序文件"
if (Test-Path $Target) {
    # 本脚本就在这个目录里跑，交给延迟的 cmd 删；工作目录必须离开这里，
    # 否则 rd 会因为「目录正被某个进程当作工作目录」而删不掉目录本身。
    $cmd = Join-Path $env:SystemRoot 'System32\cmd.exe'
    $line = '/c ping -n 3 127.0.0.1 >nul & rd /s /q "' + $Target + '"'
    Push-Location $env:SystemRoot
    try {
        Start-Process -FilePath $cmd -ArgumentList $line -WindowStyle Hidden -ErrorAction Stop
        Write-Host "  已排定删除 $Target"
    } catch {
        Write-Host "  排定删除失败：$($_.Exception.Message)"
    } finally {
        Pop-Location
    }
} else {
    Write-Host "  $Target 不存在，跳过"
}

Write-Host "卸载收尾完成，准备提示用户"
if ($problems.Count -eq 0) {
    Show-Popup "谢谢使用！" $displayName 64 $UiTimeout
} else {
    Show-Popup ("卸载已完成，但有 $($problems.Count) 项需要手动处理：`r`n`r`n- " +
        ($problems -join "`r`n- ") + "`r`n`r`n日志：$logFile") $displayName 48 $UiTimeout
}

# 弹窗关掉后确认目录真的没了，没删掉就再同步删一次
if (Test-Path $Target) {
    Start-Sleep -Seconds 1
    $cmd = Join-Path $env:SystemRoot 'System32\cmd.exe'
    Push-Location $env:SystemRoot
    try {
        Start-Process -FilePath $cmd -ArgumentList ('/c rd /s /q "' + $Target + '"') -WindowStyle Hidden -Wait -ErrorAction Stop
    } catch { }
    finally { Pop-Location }
    if (Test-Path $Target) {
        Write-Host "  目录仍然存在：$Target"
    } else {
        Write-Host "  目录已删除（二次校验）"
    }
}

Write-Host "==== 卸载结束 ===="
try { Stop-Transcript | Out-Null } catch { }
