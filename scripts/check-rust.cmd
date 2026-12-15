@echo off
setlocal
rem Fast type-check of the Rust side only (no Flutter, no packing).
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
set "CARGO_NET_GIT_FETCH_WITH_CLI=true"
set "PATH=%USERPROFILE%/.cargo/bin;%PATH%"

cd /d C:/Users/Administrator/WorkBuddy/2026-12-11-14-10-10/src
cargo check --release --features flutter --lib
exit /b %ERRORLEVEL%
