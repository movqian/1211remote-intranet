@echo off
setlocal
rem 1211Remote 1.5.9 full build: cargo (Rust) + Flutter, skip the built-in portable pack step
rem NOTE: no --hwcodec: ffmpeg headers are unavailable here; the shipped dll is built with features [flutter].
rem (we pack with scripts\pack-portable.cmd afterwards).
rem reg.exe is blocked by the local security policy, so vcvars64.bat cannot find
rem the Windows SDK. Patch INCLUDE / LIB / PATH manually, then run build.py.
set "SDK=C:/Program Files (x86)\Windows Kits\10"
set "SDKVER=10.0.26100.0"
set "MSVCBIN=C:/Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Tools\MSVC\14.44.35207\bin\Hostx64\x64"

call "C:/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Auxiliary/Build/vcvars64.bat" >nul 2>&1

set "WindowsSdkDir=%SDK%\"
set "WindowsSDKVersion=%SDKVER%\"
set "WindowsSdkBinPath=%SDK%\bin\"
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

cd /d C:/1211Remote-build/repo/src
python .\build.py --portable --flutter --skip-portable-pack
exit /b %ERRORLEVEL%
