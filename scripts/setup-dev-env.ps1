<#
  1211远程 —— Windows 编译环境搭建脚本
  适用：在 192.0.2.1 这台机器上准备 RustDesk 客户端二开的工具链。

  为什么要有这个脚本：
  本机直连 github.com 被代理阻断（git clone 报 CONNECT tunnel 502），
  但 codeload.github.com 与几个加速镜像可用，所以全部下载走镜像。

  用法（管理员 PowerShell）：
    .\setup-dev-env.ps1              # 只体检，不装任何东西
    .\setup-dev-env.ps1 rust         # 装 Rust
    .\setup-dev-env.ps1 flutter      # 装 Flutter
    .\setup-dev-env.ps1 llvm         # 装 LLVM（bindgen 需要 libclang）
    .\setup-dev-env.ps1 vs           # 装 VS2022 Build Tools（C++ 工作负载）
    .\setup-dev-env.ps1 vcpkg        # 装 vcpkg 与四个依赖库（最慢）
    .\setup-dev-env.ps1 all          # 全装

  每一步都可重复执行，已装好的会跳过。
#>

param(
    [ValidateSet('check', 'rust', 'flutter', 'llvm', 'vs', 'vcpkg', 'all')]
    [string]$Stage = 'check',
    [string]$Root = 'C:\1211Remote-build'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# ---- 已验证可用的镜像 ----------------------------------------------------
$MirrorRustup  = 'https://rsproxy.cn'
$MirrorFlutter = 'https://storage.flutter-io.cn'
$MirrorGh      = 'https://gh-proxy.com/'    # 用法：$MirrorGh + 'https://github.com/...'

# 本机 git 只在 WorkBuddy 自带的 PortableGit 里，不在系统 PATH。
$GitExe = 'C:\Users\Administrator\.workbuddy\binaries\PortableGit\versions\1.3.0\mingw64\bin\git.exe'
if (-not (Test-Path $GitExe)) {
    $c = Get-Command git -ErrorAction SilentlyContinue
    if ($c) { $GitExe = $c.Source }
}

function Write-Step($m) { Write-Host "`n=== $m ===" -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host "  [OK]  $m" -ForegroundColor Green }
function Write-Skip($m) { Write-Host "  [跳过] $m" -ForegroundColor DarkGray }
function Write-Warn($m) { Write-Host "  [注意] $m" -ForegroundColor Yellow }

function Get-Remote($Url, $Out) {
    if (Test-Path $Out) {
        $a = (Get-Item $Out).Length
        if ($a -gt 1MB) { Write-Skip "已存在 $Out ($([math]::Round($a/1MB,1)) MB)"; return }
        Remove-Item $Out -Force
    }
    Write-Host "  下载 $Url"
    # 断点续传式重试：镜像偶尔会中途断流
    for ($i = 1; $i -le 5; $i++) {
        try {
            Invoke-WebRequest -Uri $Url -OutFile $Out -TimeoutSec 1800 -UseBasicParsing
            Write-Ok "下载完成 $([math]::Round((Get-Item $Out).Length/1MB,1)) MB"
            return
        } catch {
            Write-Warn "第 $i 次失败：$($_.Exception.Message)"
            if ($i -eq 5) { throw "下载失败，请手动下载：$Url" }
        }
    }
}

function Test-Tool($Name, $Cmd) {
    $c = Get-Command $Cmd -ErrorAction SilentlyContinue
    if ($c) { Write-Ok "$Name → $($c.Source)"; return $true }
    Write-Host "  [缺]  $Name" -ForegroundColor DarkYellow
    return $false
}

# ---- 体检 ---------------------------------------------------------------
function Invoke-Check {
    Write-Step '工具链体检'
    $null = Test-Tool 'Rust (rustc)'    'rustc'
    $null = Test-Tool 'Cargo'           'cargo'
    $null = Test-Tool 'Flutter'         'flutter'
    $null = Test-Tool 'CMake'           'cmake'
    $null = Test-Tool 'Python'          'python'
    $null = Test-Tool 'Git'             'git'
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) { Write-Ok "VS 安装器已存在" } else { Write-Host "  [缺]  Visual Studio Build Tools" -ForegroundColor DarkYellow }
    if ($env:VCPKG_ROOT)      { Write-Ok "VCPKG_ROOT = $env:VCPKG_ROOT" }      else { Write-Host "  [缺]  VCPKG_ROOT 未设置" -ForegroundColor DarkYellow }
    if ($env:LIBCLANG_PATH)   { Write-Ok "LIBCLANG_PATH = $env:LIBCLANG_PATH" } else { Write-Host "  [缺]  LIBCLANG_PATH 未设置" -ForegroundColor DarkYellow }
    Write-Host "`n  磁盘剩余：$([math]::Round((Get-PSDrive C).Free/1GB,1)) GB（全套需要约 15 GB）"
    Write-Host "  下载根目录：$Root"
}

# ---- Rust ---------------------------------------------------------------
function Install-Rust {
    Write-Step 'Rust (rsproxy 镜像)'
    if (Test-Tool 'Rust' 'rustc') { return }
    New-Item -ItemType Directory -Force -Path $Root | Out-Null
    $exe = Join-Path $Root 'rustup-init.exe'
    Get-Remote "$MirrorRustup/rustup/dist/x86_64-pc-windows-msvc/rustup-init.exe" $exe
    $env:RUSTUP_DIST_SERVER  = $MirrorRustup
    $env:RUSTUP_UPDATE_ROOT  = "$MirrorRustup/rustup"
    & $exe -y --default-toolchain stable-x86_64-pc-windows-msvc --profile minimal
    Write-Warn '新开的终端才会生效；之后换镜像可保留这两个环境变量。'
}

# ---- Flutter ------------------------------------------------------------
function Install-Flutter {
    Write-Step 'Flutter SDK (flutter-io.cn 镜像)'
    if (Test-Tool 'Flutter' 'flutter') { return }
    New-Item -ItemType Directory -Force -Path $Root | Out-Null

    # 固定 3.24.5：pubspec.lock 与 .github/patches 都按 3.24.x 生成，
    # 换成其它 stable 会让 `flutter pub get --enforce-lockfile` 直接失败。
    $wantVer = '3.24.5'
    $json = Invoke-RestMethod -Uri "$MirrorFlutter/flutter_infra_release/releases/releases_windows.json" -TimeoutSec 120
    $stable = $json.releases | Where-Object { $_.version -eq $wantVer } | Select-Object -First 1
    if (-not $stable) { throw "镜像里找不到 Flutter $wantVer" }
    $zipUrl = ($json.base_url.TrimEnd('/')) + '/' + $stable.archive
    Write-Host "  版本 $($stable.version)"

    $zip = Join-Path $Root 'flutter.zip'
    Get-Remote $zipUrl $zip
    $dest = Join-Path $Root 'flutter'
    if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
    Expand-Archive -Path $zip -DestinationPath $Root -Force
    Write-Ok "已解压到 $dest"
    Write-Warn '把这个加进 PATH：' + "$dest\bin"
    Write-Warn '国内建议再设两个变量，否则 pub 拉包会很慢：'
    Write-Host '     PUB_HOSTED_URL=https://pub.flutter-io.cn'
    Write-Host '     FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn'
}

# ---- LLVM ---------------------------------------------------------------
function Install-LLVM {
    Write-Step 'LLVM（RustDesk 的 bindgen 需要 libclang）'
    if ($env:LIBCLANG_PATH -and (Test-Path $env:LIBCLANG_PATH)) { Write-Skip "LIBCLANG_PATH 已指向 $env:LIBCLANG_PATH"; return }
    New-Item -ItemType Directory -Force -Path $Root | Out-Null
    $ver = '15.0.6'
    $exe = Join-Path $Root "LLVM-$ver-win64.exe"
    Get-Remote ($MirrorGh + "https://github.com/llvm/llvm-project/releases/download/llvmorg-$ver/LLVM-$ver-win64.exe") $exe
    $dest = Join-Path $Root 'LLVM'
    Write-Host "  静默安装到 $dest（约 2 GB，几分钟）"
    # 不用 Start-Process：本机环境块里同时存在 HTTPS_PROXY 与 https_proxy，
    # .NET 建 ProcessStartInfo 时按大小写不敏感字典插入会直接抛异常，
    # 而删掉任一份都会连带删掉代理本身。直接调用绕过这个字典。
    & $exe /S "/D=$dest"
    if ($LASTEXITCODE -ne 0 -and -not (Test-Path "$dest\bin\libclang.dll")) {
        throw "LLVM 静默安装失败（exit $LASTEXITCODE）"
    }
    [Environment]::SetEnvironmentVariable('LIBCLANG_PATH', "$dest\bin", 'Machine')
    $env:LIBCLANG_PATH = "$dest\bin"
    Write-Ok "LIBCLANG_PATH = $dest\bin"
}

# ---- VS Build Tools -----------------------------------------------------
function Install-VS {
    Write-Step 'Visual Studio 2022 Build Tools（C++ 工作负载）'
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        $has = & $vswhere -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        if ($has) { Write-Skip "已装 VC 工具链：$has"; return }
    }
    New-Item -ItemType Directory -Force -Path $Root | Out-Null
    $exe = Join-Path $Root 'vs_BuildTools.exe'
    Get-Remote 'https://aka.ms/vs/17/release/vs_BuildTools.exe' $exe
    Write-Host '  静默安装（约 6 GB，10–30 分钟，别关窗口）'
    # 同 LLVM：不走 Start-Process，避免 HTTPS_PROXY/https_proxy 重复键异常。
    # --wait 让引导器等到底，否则它拉起 setup.exe 就退出。
    # __COMPAT_LAYER=RunAsInvoker：引导器会用 ShellExecute(runas) 拉起子安装器，
    # 在无交互桌面的会话里 UAC 弹不出来，直接 0x80070642 失败。当前进程本身
    # 已经是管理员 token，让子进程别再去要提权即可。
    $oldLayer = $env:__COMPAT_LAYER
    $env:__COMPAT_LAYER = 'RunAsInvoker'
    try {
        & $exe --quiet --wait --norestart --nocache `
            --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended
    } finally {
        $env:__COMPAT_LAYER = $oldLayer
    }
    Write-Ok 'VS Build Tools 安装进程已返回'
}

# ---- vcpkg --------------------------------------------------------------
function Install-Vcpkg {
    Write-Step 'vcpkg 与全部原生依赖（manifest 模式，与官方 CI 一致）'
    New-Item -ItemType Directory -Force -Path $Root | Out-Null
    $vroot = Join-Path $Root 'vcpkg'
    # 官方 CI 锁定的 vcpkg 提交（.github/workflows/flutter-build.yml 的 VCPKG_COMMIT_ID）
    $vcpkgCommit = '9e593bb18ea69cc5095e012465dcd675a822ed0d'
    $triplet = 'x64-windows-static'

    if (-not (Test-Path (Join-Path $vroot 'vcpkg.exe'))) {
        # 必须是 git 仓库：vcpkg.json 用的是 builtin-baseline，
        # 没有 .git 时 vcpkg 无法 checkout 那个 baseline，会直接报错退出。
        if (Test-Path $vroot) { Remove-Item $vroot -Recurse -Force }
        Write-Host "  git clone vcpkg（只取最新一层，然后 checkout $($vcpkgCommit.Substring(0,8))）"
        & $GitExe clone --filter=blob:none --no-checkout https://github.com/microsoft/vcpkg $vroot
        if (-not $?) { throw 'vcpkg clone 失败：检查网络或改用 gh-proxy' }
        Push-Location $vroot
        & $GitExe checkout $vcpkgCommit
        Pop-Location
        & (Join-Path $vroot 'bootstrap-vcpkg.bat')
        if (-not $?) { throw 'bootstrap-vcpkg.bat 失败' }
    }

    # port 源码大多从 github 拉，git 走镜像；curl 走 GitHub 直连（实测可用）。
    & $GitExe config --global "url.$($MirrorGh)https://github.com/.insteadOf" 'https://github.com/'

    [Environment]::SetEnvironmentVariable('VCPKG_ROOT', $vroot, 'Machine')
    $env:VCPKG_ROOT = $vroot

    # 在 src 目录执行，vcpkg 会读 vcpkg.json 装齐 aom/libjpeg-turbo/libsodium/
    # opus/libvpx/libyuv/mfx-dispatch/ffmpeg（含 amf/nvcodec/qsv）。
    Write-Warn '这一步最慢（1–2 小时，ffmpeg/libvpx 会真的编译），可以另开窗口跑：'
    Write-Host "    cd C:\Users\Administrator\WorkBuddy\2026-12-11-14-10-10\src"
    Write-Host "    $vroot\vcpkg install --triplet $triplet --x-install-root=`"$vroot\installed`""
}

# ---- 执行 ---------------------------------------------------------------
switch ($Stage) {
    'check'   { Invoke-Check }
    'rust'    { Install-Rust }
    'flutter' { Install-Flutter }
    'llvm'    { Install-LLVM }
    'vs'      { Install-VS }
    'vcpkg'   { Install-Vcpkg }
    'all'     { Install-VS; Install-Rust; Install-LLVM; Install-Flutter; Install-Vcpkg; Invoke-Check }
}

