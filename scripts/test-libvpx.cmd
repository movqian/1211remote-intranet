@echo off
setlocal
set "SDK=C:/Program Files (x86)\Windows Kits\10"
set "SDKVER=10.0.26100.0"
set "MSVCBIN=C:/Program Files (x86)\Microsoft Visual Studio/2022/BuildTools/VC/Tools/MSVC/14.44.35207/bin/Hostx64/x64"

call "C:/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Auxiliary/Build/vcvars64.bat" >nul 2>&1

set "WindowsSdkDir=%SDK%\"
set "WindowsSDKVersion=%SDKVER%\"
set "PATH=%MSVCBIN%;%SDK%\bin\%SDKVER%\x64;%PATH%"
set "INCLUDE=%SDK%\Include\%SDKVER%\ucrt;%SDK%\Include\%SDKVER%\um;%SDK%\Include\%SDKVER%\shared;%SDK%\Include\%SDKVER%\winrt;%INCLUDE%"
set "LIB=%SDK%\Lib\%SDKVER%\ucrt\x64;%SDK%\Lib\%SDKVER%\um\x64;%LIB%"
set "VCPKG_ROOT=C:/1211Remote-build/vcpkg3"
set "IncludePath=%INCLUDE%"
set "LibraryPath=%LIB%"

cd /d C:/1211Remote-build/vcpkg3
echo === env check ===
echo INCLUDE=%INCLUDE%
echo.
"%VCPKG_ROOT%/vcpkg.exe" install libvpx:x64-windows-static --overlay-triplets=C:/Users/Administrator/WorkBuddy/2026-12-11-14-10-10/src/res/vcpkg-triplets --x-install-root=C:/1211Remote-build/vcpkg3/installed-test --clean-after-build
echo VCPKG_EXIT=%ERRORLEVEL%
exit /b %ERRORLEVEL%
