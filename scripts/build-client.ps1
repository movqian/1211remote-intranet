<#
  1211远程 —— 一键构建 Windows 客户端
  按官方 .github/workflows/flutter-build.yml 的 windows-2022 任务参数固化。

  前置：setup-dev-env.ps1 all 已跑完（VS BuildTools / Rust / LLVM / Flutter / vcpkg+依赖）

  用法（管理员 PowerShell）：
    .\build-client.ps1               # 完整构建，产出安装包
    .\build-client.ps1 -SkipVcpkg    # 依赖已装好，只编译
    .\build-client.ps1 -CargoOnly    # 只编 Rust 库，最快验证补丁能过编译
#>

param(
    [string]$Root = 'C:\1211Remote-build',
    [switch]$SkipVcpkg,
    [switch]$CargoOnly
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$src      = 'C:\Users\Administrator\WorkBuddy\2026-12-11-14-10-10\src'
$flutter  = Join-Path $Root 'flutter'
$llvm     = Join-Path $Root 'LLVM'
$vcpkg    = Join-Path $Root 'vcpkg3'
$triplet  = 'x64-windows-static'
$logDir   = Join-Path $Root 'logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

function Write-Step($m) { Write-Host "`n=== $m ===" -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host "  [OK]  $m" -ForegroundColor Green }

# ---- 环境变量 -----------------------------------------------------------
Write-Step '环境变量'
$env:PATH = "$flutter\bin;" + "$env:USERPROFILE\.cargo\bin;" + $env:PATH
$env:LIBCLANG_PATH = "$llvm\bin"
$env:VCPKG_ROOT = $vcpkg
$env:PUB_HOSTED_URL = 'https://pub.flutter-io.cn'
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn'
$env:RUSTFLAGS = ''   # 绝不带 -C target-feature，vcpkg 是静态 lib
$env:VCPKG_DEFAULT_TRIPLET = $triplet
# 让 cargo 走国内镜像（rsproxy），否则首次拉 ~700 个 crate 会很久
if (-not (Test-Path "$env:USERPROFILE\.cargo\config.toml")) {
    New-Item -ItemType Directory -Force -Path "$env:USERPROFILE\.cargo" | Out-Null
    @"
[source.crates-io]
replace-with = 'rsproxy-sparse'

[source.rsproxy-sparse]
registry = "sparse+https://rsproxy.cn/index/"

[registries.rsproxy]
index = "sparse+https://rsproxy.cn/index/"

[net]
git-fetch-with-cli = true
"@ | Set-Content -Path "$env:USERPROFILE\.cargo\config.toml" -Encoding UTF8
}
Write-Ok "PATH / LIBCLANG_PATH / VCPKG_ROOT 就绪"

foreach ($p in @("$flutter\bin\flutter.bat", "$env:USERPROFILE\.cargo\bin\cargo.exe", "$llvm\bin\libclang.dll")) {
    if (-not (Test-Path $p)) { throw "缺少 $p —— 先跑 setup-dev-env.ps1 all" }
}

# ---- vcpkg 依赖 ---------------------------------------------------------
if (-not $SkipVcpkg) {
    Write-Step "vcpkg install（triplet $triplet，manifest 模式）"
    Push-Location $src
    & "$vcpkg\vcpkg.exe" install --triplet $triplet --x-install-root="$vcpkg\installed" 2>&1 |
        Tee-Object -FilePath "$logDir\vcpkg-install.log"
    $code = $LASTEXITCODE
    Pop-Location
    if ($code -ne 0) {
        throw "vcpkg install 失败，看 $logDir\vcpkg-install.log（ffmpeg 日志在 $vcpkg\buildtrees\ffmpeg）"
    }
    Write-Ok 'native 依赖装齐'
}

# ---- 只编 Rust 库（最快验证补丁） ---------------------------------------
if ($CargoOnly) {
    Write-Step 'cargo build --lib --release（验证补丁能过编译）'
    Push-Location $src
    & "$env:USERPROFILE\.cargo\bin\cargo.exe" build --locked --features "flutter,hwcodec" --lib --release 2>&1 |
        Tee-Object -FilePath "$logDir\cargo-build.log"
    $code = $LASTEXITCODE
    Pop-Location
    if ($code -ne 0) { throw "cargo 编译失败，看 $logDir\cargo-build.log" }
    if (-not (Test-Path "$src\target\release\librustdesk.dll")) { throw 'librustdesk.dll 没生成' }
    Write-Ok 'librustdesk.dll 生成成功（补丁通过编译）'
    return
}

# ---- Flutter 依赖 -------------------------------------------------------
Write-Step 'flutter pub get --enforce-lockfile'
Push-Location "$src\flutter"
& "$flutter\bin\flutter.bat" pub get --enforce-lockfile 2>&1 | Tee-Object -FilePath "$logDir\flutter-pubget.log"
if ($LASTEXITCODE -ne 0) { Pop-Location; throw 'pub get 失败（pubspec.lock 与 Flutter 3.24.5 不匹配？）' }
Pop-Location
Write-Ok 'flutter 依赖就绪'

# ---- 构建 ---------------------------------------------------------------
Write-Step 'build.py --portable --flutter --hwcodec'
Push-Location $src
python .\build.py --portable --flutter --hwcodec 2>&1 | Tee-Object -FilePath "$logDir\build.log"
$code = $LASTEXITCODE
Pop-Location
if ($code -ne 0) { throw "构建失败，看 $logDir\build.log" }

$out = Get-ChildItem "$src\rustdesk-*-install.exe" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($out) {
    Write-Ok "安装包：$($out.FullName)  ($([math]::Round($out.Length/1MB,1)) MB)"
} else {
    Write-Host "  构建完成，但没找到 install.exe；exe 在 $src\flutter\build\windows\x64\runner\Release" -ForegroundColor Yellow
}
