<#
  1211Remote —— vcpkg 原生依赖自愈安装循环（Windows / 本机受限网络）

  本机三个环境问题都已在此脚本内解决：
  1) reg.exe 被安全策略禁用 → vcvars64 探测不到 Windows SDK，
     手工补 WindowsSdkDir / PATH / INCLUDE / LIB；
  2) vcpkg 会重置构建进程的 INCLUDE / LIB → 用 overlay triplet
     (res/vcpkg-triplets/x64-windows{,-static}.cmake) 做 VCPKG_ENV_PASSTHROUGH；
  3) 代理只放行部分域名 → 一旦 vcpkg 报下载失败，就把该 URL 从 gh-proxy
     镜像用 curl 断点续传补进 downloads/，再重跑。

  用法：powershell -ExecutionPolicy Bypass -File .\build-natives-loop.ps1 [-MaxRounds 40]
#>
param([int]$MaxRounds = 40)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$vcpkgRoot = 'C:\1211Remote-build\vcpkg3'
$src       = 'C:\Users\Administrator\WorkBuddy\2026-12-11-14-10-10\src'
$dl        = Join-Path $vcpkgRoot 'downloads'
$log       = 'C:\1211Remote-build\vcpkg-out.log'
$sdk       = 'C:\Program Files (x86)\Windows Kits\10'
$sdkVer    = '10.0.26100.0'
$msvcBin   = 'C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Tools\MSVC\14.44.35207\bin\Hostx64\x64'
$curl      = "$env:SystemRoot\System32\curl.exe"
$mirrors   = @('https://gh-proxy.com/', 'https://ghfast.top/', 'https://hk.gh-proxy.com/')

# ---- 1. 导入 vcvars 环境（cl/link 位置、VC 库目录），再补 SDK ----
$dump = & cmd /c "`"C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat`" >nul 2>&1 && set" 2>$null
foreach ($line in $dump) {
    if ($line -match '^([^=]+)=(.*)$') {
        try { Set-Item -Path "env:$($matches[1])" -Value $matches[2] -ErrorAction Stop } catch { }
    }
}
$env:WindowsSdkDir      = "$sdk\"
$env:WindowsSDKVersion  = "$sdkVer\"
$env:WindowsSdkBinPath  = "$sdk\bin\"
$env:PATH               = "$msvcBin;$sdk\bin\$sdkVer\x64;$env:PATH"
$env:INCLUDE            = "$sdk\Include\$sdkVer\ucrt;$sdk\Include\$sdkVer\um;$sdk\Include\$sdkVer\shared;$sdk\Include\$sdkVer\winrt;$env:INCLUDE"
$env:LIB                = "$sdk\Lib\$sdkVer\ucrt\x64;$sdk\Lib\$sdkVer\um\x64;$env:LIB"
# MSBuild 系端口（libvpx）不看 INCLUDE/LIB，而是用 IncludePath / LibraryPath 属性；
# 环境变量会被 MSBuild 当作初始属性，等于把 SDK 路径喂给它。
$env:IncludePath        = "$sdk\Include\$sdkVer\ucrt;$sdk\Include\$sdkVer\um;$sdk\Include\$sdkVer\shared;$sdk\Include\$sdkVer\winrt;$env:INCLUDE"
$env:LibraryPath        = "$sdk\Lib\$sdkVer\ucrt\x64;$sdk\Lib\$sdkVer\um\x64;$env:LIB"
$env:VCPKG_ROOT         = $vcpkgRoot
$env:VCPKG_DEFAULT_TRIPLET = 'x64-windows-static'

Write-Host "cl.exe : $((Get-Command cl.exe -ErrorAction SilentlyContinue).Source)"
Write-Host "rc.exe : $((Get-Command rc.exe -ErrorAction SilentlyContinue).Source)"
Write-Host "LIB    : $env:LIB"

# ---- 2. 代理变量归一化 ----
# 本会话的父进程里 http_proxy 和 HTTP_PROXY 同时存在，.NET 建进程时按大小写不敏感
# 字典插入会抛 "Item has already been added"，MSBuild 系端口（libvpx 等）必挂。
# 清掉所有大小写变体后只留一组小写，curl / vcpkg 仍能走代理。
foreach ($n in 'http_proxy', 'HTTP_PROXY', 'https_proxy', 'HTTPS_PROXY', 'all_proxy', 'ALL_PROXY', 'no_proxy', 'NO_PROXY') {
    try { [Environment]::SetEnvironmentVariable($n, $null) } catch { }
}
$env:http_proxy  = 'http://127.0.0.1:57229'
$env:https_proxy = 'http://127.0.0.1:57229'
try {
    $psi = New-Object System.Diagnostics.ProcessStartInfo 'cmd.exe'
    Write-Output ("env dictionary OK, entries=" + $psi.EnvironmentVariables.Count)
} catch {
    Write-Output ("env dictionary STILL BROKEN: " + $_.Exception.Message) -ForegroundColor Red
}

New-Item -ItemType Directory -Force -Path $dl | Out-Null

function Test-ArchiveOk([string]$path, [string]$name) {
    if ($name -match '\.tar\.gz$|\.tgz$') {
        & "$env:SystemRoot\System32\tar.exe" -tzf $path > $null 2>&1
        return ($LASTEXITCODE -eq 0)
    }
    if ($name -match '\.zip$') {
        & "$vcpkgRoot\downloads\tools\7zip-26.02-windows\7z.exe" t $path > $null 2>&1
        return ($LASTEXITCODE -eq 0)
    }
    return ((Get-Item $path).Length -gt 1KB)
}

function Get-UrlToCache([string]$url, [string]$name) {
    $target = Join-Path $dl $name
    if ((Test-Path $target) -and (Get-Item $target).Length -gt 1KB) {
        if (Test-ArchiveOk $target $name) {
            Write-Host "  [缓存可用] $name" -ForegroundColor DarkGray
            return $true
        }
        Write-Host "  [缓存损坏，重下] $name" -ForegroundColor Yellow
        Remove-Item $target -Force -ErrorAction SilentlyContinue
    }
    $candidates = @()
    if ($url -match 'github\.com|githubusercontent|codeload') {
        foreach ($m in $mirrors) { $candidates += ($m + $url) }
    }
    $candidates += $url
    foreach ($c in $candidates) {
        # 镜像对 archive 类地址不支持 Range，只能整包重下；
        # 每次下载后用 tar/7z 校验完整性，不合格就再来一遍。
        for ($try = 1; $try -le 4; $try++) {
            Write-Host "  拉取 $name (第 $try 次) <- $c" -ForegroundColor DarkGray
            Remove-Item $target -Force -ErrorAction SilentlyContinue
            & $curl -L --retry 5 --retry-delay 3 --retry-all-errors `
                --connect-timeout 30 --max-time 2400 -s -o $target $c
            if (-not (Test-Path $target)) { continue }
            if (Test-ArchiveOk $target $name) {
                Write-Host ("  [OK] $name  " + [math]::Round((Get-Item $target).Length/1MB,1) + " MB") -ForegroundColor Green
                return $true
            }
            Write-Host ("  不完整 (" + [math]::Round((Get-Item $target).Length/1MB,1) + " MB)，重下") -ForegroundColor Yellow
        }
    }
    return $false
}

Push-Location $src
for ($round = 1; $round -le $MaxRounds; $round++) {
    Write-Host "`n===== 第 $round 轮 =====" -ForegroundColor Cyan
    $out = & "$vcpkgRoot\vcpkg.exe" install --triplet x64-windows-static --x-install-root="$vcpkgRoot\installed" 2>&1 | Out-String
    $code = $LASTEXITCODE
    $out | Set-Content -Path $log -Encoding UTF8
    Write-Host ($out.Substring([Math]::Max(0, $out.Length - 900)))

    if ($code -eq 0) {
        Write-Host "`n全部依赖安装完成" -ForegroundColor Green
        break
    }

    # 收集所有 "Downloading <url> -> <file>" 行，镜像补齐后重跑
    $ms = [regex]::Matches($out, 'Downloading\s+(https?://[^\s]+)\s+->\s+(\S+)')
    if ($ms.Count -gt 0) {
        foreach ($m in $ms) { Get-UrlToCache $m.Groups[1].Value $m.Groups[2].Value | Out-Null }
        continue
    }

    # 没有下载失败行，但确实失败了 → 打印关键错误后停下等人工判断
    $errs = ($out -split "`n" | Where-Object { $_ -match 'error:|CMake Error|FAILED' } | Select-Object -First 8) -join "`n"
    Write-Host $errs -ForegroundColor Red
    Write-Host "`n非下载类错误，停止（完整日志 $log）" -ForegroundColor Red
    break
}
Pop-Location






