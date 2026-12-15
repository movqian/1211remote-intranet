@echo off
setlocal
rem 1211Remote client build - Flutter only, reuse the existing librustdesk.dll.
rem 本次只改 Dart（菜单），不需要重编 Rust；hwcodec 的 ffmpeg 头文件环境已经不可用，
rem 所以用 --skip-cargo 跳过 cargo，直接复用 target/release/librustdesk.dll。
set "SDK=C:/Program Files (x86)\Windows Kits\10"
set "SDKVER=10.0.26100.0"
set "MSVCBIN=C:/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Tools/MSVC/14.44.35207/bin/Hostx64/x64"

call "C:/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Auxiliary/Build/vcvars64.bat" >nul 2>&1

set "WindowsSdkDir=%SDK%\"
set "WindowsSDKVersion=%SDKVER%\"
set "PATH=%MSVCBIN%;%SDK%\bin\%SDKVER%\x64;%PATH%"
set "INCLUDE=%SDK%\Include\%SDKVER%\ucrt;%SDK%\Include\%SDKVER%\um;%SDK%\Include\%SDKVER%\shared;%SDK%\Include\%SDKVER%\winrt;%INCLUDE%"
set "LIB=%SDK%\Lib\%SDKVER%\ucrt\x64;%SDK%\Lib\%SDKVER%\um\x64;%LIB%"

set "LIBCLANG_PATH=C:/1211Remote-build/LLVM/bin"
set "VCPKG_ROOT=C:/1211Remote-build/vcpkg3"
set "VCPKG_DEFAULT_TRIPLET=x64-windows-static"
set "PUB_HOSTED_URL=https://pub.flutter-io.cn"
set "FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn"
set "CARGO_NET_GIT_FETCH_WITH_CLI=true"
set "PATH=C:/1211Remote-build/flutter/bin;%USERPROFILE%/.cargo/bin;%PATH%"

cd /d C:/Users/Administrator/WorkBuddy/2026-12-11-14-10-10/src
python .\build.py --portable --flutter --hwcodec --skip-cargo --skip-portable-pack
exit /b %ERRORLEVEL%
