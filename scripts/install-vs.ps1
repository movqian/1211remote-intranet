<#
  安装 VS2022 Build Tools —— 绕过无法弹 UAC 的问题。
  本机 ConsentPromptBehaviorAdmin=0（静默提权），但从管道里 ShellExecute 子进程会报
  0x80070642。改用 COM Shell.Application + runas，由外壳去提权并启动。

  用法：.\install-vs.ps1 [-WaitMinutes 45]
#>
param([int]$WaitMinutes = 45)

$exe  = 'C:\1211Remote-build\vs_BuildTools.exe'
$args = '--quiet --wait --norestart --nocache --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended'
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"

if (Test-Path $vswhere) {
    $has = & $vswhere -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if ($has) { Write-Host "[跳过] VC 工具链已在 $has" -ForegroundColor Green; exit 0 }
}

Write-Host "通过 Shell.Application runas 启动 Build Tools 安装器..."
$sh = New-Object -ComObject Shell.Application
try {
    $sh.ShellExecute($exe, $args, '', 'runas', 0)
} catch {
    Write-Host "ShellExecute 失败：$($_.Exception.Message)" -ForegroundColor Red
}

$deadline = (Get-Date).AddMinutes($WaitMinutes)
$seen = $false
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 20
    if (Test-Path $vswhere) {
        $has = & $vswhere -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
        if ($has) { Write-Host "[完成] VC 工具链：$has" -ForegroundColor Green; exit 0 }
    }
    $procs = Get-Process | Where-Object { $_.Name -match 'vs_|setup|Install' }
    if ($procs) { $seen = $true; Write-Host ("  进行中，进程：" + (($procs | Select-Object -ExpandProperty Name) -join ',')) }
    else { Write-Host "  等待安装器出现..." }
}

if (-not $seen) {
    Write-Host "[失败] 安装器从未启动，UAC/会话限制未绕过" -ForegroundColor Red
} else {
    Write-Host "[超时] 安装仍在进行，稍后用 vswhere 检查" -ForegroundColor Yellow
}

