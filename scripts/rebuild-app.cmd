@echo off
setlocal
rem 1211Remote - rebuild client WITHOUT re-packing (Dart-only changes).
rem Compiles Flutter + Rust, leaves Release\ folder ready for pack-portable.cmd.
set "SDK=C:/Program Files (x86)/Windows Kits/10"
set "SDKVER=10.0.26100.0"
set "MSVCBIN=C:/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Tools/MSVC/14.44.35207/bin/Hostx64/x64"

call "C:/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Auxiliary/Build/vcvars64.bat" >nul 2>&1

set "WindowsSdkDir=C:/Program Files (x86)/Windows Kits/10/"
set "WindowsSDKVersion=10.0.26100.0/"
set "PATH=%MSVCBIN%;C:/Program Files (x86)/Windows Kits/10/bin/10.0.26100.0/x64;%PATH%"
set "INCLUDE=C:/Program Files (x86)/Windows Kits/10/Include/10.0.26100.0/ucrt;C:/Program Files (x86)/Windows Kits/10/Include/10.0.26100.0/um;C:/Program Files (x86)/Windows Kits/10/Include/10.0.26100.0/shared;C:/Program Files (x86)/Windows Kits/10/Include/10.0.26100.0/winrt;%INCLUDE%"
set "LIB=C:/Program Files (x86)/Windows Kits/10/Lib/10.0.26100.0/ucrt/x64;C:/Program Files (x86)/Windows Kits/10/Lib/10.0.26100.0/um/x64;%LIB%"

set "LIBCLANG_PATH=C:/1211Remote-build/LLVM/bin"
set "VCPKG_ROOT=C:/1211Remote-build/vcpkg3"
set "VCPKG_DEFAULT_TRIPLET=x64-windows-static"
set "http_proxy="
set "https_proxy="
set "HTTP_PROXY="
set "HTTPS_PROXY="
set "all_proxy="
set "ALL_PROXY="
set "PUB_HOSTED_URL=https://pub.flutter-io.cn"
set "FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn"
set "CARGO_NET_GIT_FETCH_WITH_CLI=true"
set "PATH=C:/1211Remote-build/flutter/bin;%USERPROFILE%/.cargo/bin;%PATH%"

cd /d C:/Users/Administrator/WorkBuddy/2026-12-11-14-10-10/src
python .\build.py --portable --flutter --skip-portable-pack
exit /b %ERRORLEVEL%
