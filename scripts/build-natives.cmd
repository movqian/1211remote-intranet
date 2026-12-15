@echo off
setlocal
rem reg.exe is blocked by the local security policy, so vcvars64.bat cannot locate
rem the Windows SDK through the registry. rc.exe / mt.exe never reach PATH and
rem INCLUDE / LIB miss the SDK entries, which makes cl.exe fail the CMake compiler
rem check (LNK1104: cannot open file 'kernel32.lib'). Patch the env manually.
set "SDK=C:/Program Files (x86)\Windows Kits\10"
set "SDKVER=10.0.26100.0"

call "C:/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Auxiliary/Build/vcvars64.bat" >nul 2>&1

set "WindowsSdkDir=%SDK%\"
set "WindowsSDKVersion=%SDKVER%\"
set "WindowsSdkBinPath=%SDK%\bin\"
set "PATH=%SDK%\bin\%SDKVER%\x64;%PATH%"
set "INCLUDE=%SDK%\Include\%SDKVER%\ucrt;%SDK%\Include\%SDKVER%\um;%SDK%\Include\%SDKVER%\shared;%SDK%\Include\%SDKVER%\winrt;%INCLUDE%"
set "LIB=%SDK%\Lib\%SDKVER%\ucrt\x64;%SDK%\Lib\%SDKVER%\um\x64;%LIB%"

set VCPKG_ROOT=C:/1211Remote-build/vcpkg3
set VCPKG_DEFAULT_TRIPLET=x64-windows-static
cd /d C:/Users/Administrator/WorkBuddy/2026-12-11-14-10-10/src
"C:/1211Remote-build/vcpkg3/vcpkg.exe" install --triplet x64-windows-static --x-install-root=C:/1211Remote-build/vcpkg3/installed
exit /b %ERRORLEVEL%
