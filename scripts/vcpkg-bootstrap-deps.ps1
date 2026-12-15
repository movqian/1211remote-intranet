<#
  vcpkg 依赖自动预取 + 安装。
  本机代理只放行部分域名，vcpkg 内置 curl 连不上 github releases，
  也没有可用的 IE 代理路径。这里反复运行 vcpkg，一旦它报某个下载失败，
  就把该文件从 gh-proxy 镜像取到 downloads/ 后重试，直到依赖装完。

  用法：.\vcpkg-bootstrap-deps.ps1 [-MaxRounds 60]
#>
param([int]$MaxRounds = 60)

$ErrorActionPreference = 'Continue'
$vcpkgRoot = 'C:\1211Remote-build\vcpkg3'
$dl   = Join-Path $vcpkgRoot 'downloads'
$src  = 'C:\Users\Administrator\WorkBuddy\2026-12-11-14-10-10\src'
$log  = 'C:\1211Remote-build\vcpkg-install.log'
$proxy = 'https://gh-proxy.com/'

New-Item -ItemType Directory -Force -Path $dl | Out-Null
$env:VCPKG_ROOT = $vcpkgRoot
$env:VCPKG_DEFAULT_TRIPLET = 'x64-windows-static'

function Get-UrlToCache([string]$url, [string]$name) {
    $target = Join-Path $dl $name
    if ((Test-Path $target) -and (Get-Item $target).Length -gt 1KB) {
        Write-Host "  [缓存已有] $name" -ForegroundColor DarkGray
        return $true
    }
    $candidates = @()
    if ($url -match 'github\.com|githubusercontent') {
        $candidates += ($proxy + $url)
    }
    $candidates += $url
    $curl = "$env:SystemRoot\System32\curl.exe"
    foreach ($c in $candidates) {
        try {
            Write-Host "  拉取 $name"
            # Invoke-WebRequest 在本机代理下会中途截断（大文件只到 ~100MB），改 curl 续传。
            & $curl -L --retry 10 --retry-delay 3 --retry-all-errors -C - `
                --connect-timeout 30 --max-time 3600 -s -o $target $c
            if ((Test-Path $target) -and (Get-Item $target).Length -gt 1KB) {
                Write-Host ("  [OK] $name  " + [math]::Round((Get-Item $target).Length/1MB,1) + " MB") -ForegroundColor Green
                return $true
            }
        } catch {
            Write-Host ("  失败 " + $c.Substring(0,[Math]::Min(80,$c.Length)) + " :: " + $_.Exception.Message) -ForegroundColor Yellow
        }
    }
    return $false
}

Push-Location $src
for ($round = 1; $round -le $MaxRounds; $round++) {
    Write-Host "`n===== 第 $round 轮 =====" -ForegroundColor Cyan
    $out = & "$vcpkgRoot\vcpkg.exe" install --triplet x64-windows-static --x-install-root="$vcpkgRoot\installed" 2>&1 | Out-String
    $out | Set-Content -Path $log -Encoding UTF8
    Write-Host ($out.Substring([Math]::Max(0,$out.Length - 1200)))

    if ($out -match 'error:.*(download|curl)|Downloading\s+https?://') {
        $ms = [regex]::Matches($out, 'Downloading\s+(https?://[^\s]+)\s+->\s+(\S+)')
        if ($ms.Count -eq 0) {
            Write-Host "  报错但没解析出下载地址，停止" -ForegroundColor Red
            break
        }
        foreach ($m in $ms) {
            Get-UrlToCache $m.Groups[1].Value $m.Groups[2].Value | Out-Null
        }
        continue
    }
    if ($out -match 'error:') {
        Write-Host "  非下载类错误，停止（见 $log）" -ForegroundColor Red
        break
    }
    Write-Host "`n全部依赖安装完成" -ForegroundColor Green
    break
}
Pop-Location


