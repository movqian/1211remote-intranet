@echo off
setlocal
set "SDK=C:/Program Files (x86)/Windows Kits/10"
set "SDKVER=10.0.26100.0"
set "MSVCBIN=C:/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Tools/MSVC/14.44.35207/bin/Hostx64/x64"

call "C:/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Auxiliary/Build/vcvars64.bat" >nul 2>&1

set "WindowsSdkDir=C:/Program Files (x86)/Windows Kits/10/"
set "WindowsSDKVersion=10.0.26100.0/"
set "PATH=%MSVCBIN%;C:/Program Files (x86)/Windows Kits/10/bin/10.0.26100.0/x64;%PATH%"
set "INCLUDE=C:/Program Files (x86)/Windows Kits/10/Include/10.0.26100.0/ucrt;C:/Program Files (x86)/Windows Kits/10/Include/10.0.26100.0/um;C:/Program Files (x86)/Windows Kits/10/Include/10.0.26100.0/shared;C:/Program Files (x86)/Windows Kits/10/Include/10.0.26100.0/winrt;%INCLUDE%"
set "LIB=C:/Program Files (x86)/Windows Kits/10/Lib/10.0.26100.0/ucrt/x64;C:/Program Files (x86)/Windows Kits/10/Lib/10.0.26100.0/um/x64;%LIB%"
set "IncludePath=%INCLUDE%"
set "LibraryPath=%LIB%"
set "VCPKG_ROOT=C:/1211Remote-build/vcpkg3"

rem MSBuild (.NET) builds a case-insensitive env dictionary, so having both
rem http_proxy and HTTP_PROXY makes CL.exe fail with MSB6001. Clear them all.
set "http_proxy="
set "https_proxy="
set "HTTP_PROXY="
set "HTTPS_PROXY="
set "all_proxy="
set "ALL_PROXY="
set "no_proxy="
set "NO_PROXY="

cd /d C:/1211Remote-build/vcpkg3
"%VCPKG_ROOT%/vcpkg.exe" remove aom:x64-windows-static libvpx:x64-windows-static libyuv:x64-windows-static opus:x64-windows-static libjpeg-turbo:x64-windows-static --recurse --x-install-root=C:/1211Remote-build/vcpkg3/installed
"%VCPKG_ROOT%/vcpkg.exe" install aom:x64-windows-static libvpx:x64-windows-static libyuv:x64-windows-static opus:x64-windows-static libjpeg-turbo:x64-windows-static --overlay-ports=C:/1211Remote-build/overlay-custom --overlay-triplets=C:/Users/Administrator/WorkBuddy/2026-12-11-14-10-10/src/res/vcpkg-triplets --x-install-root=C:/1211Remote-build/vcpkg3/installed
echo VCPKG_EXIT=%ERRORLEVEL%
exit /b %ERRORLEVEL%
