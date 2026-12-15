@echo off
setlocal
set "MSVCBIN=C:/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Tools/MSVC/14.44.35207/bin/Hostx64/x64"
call "C:/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Auxiliary/Build/vcvars64.bat" >nul 2>&1
rem winres builds an SDK path from WindowsSdkDir; with the SDK version dir unset
rem it falls back to the rc.exe that sits next to cl.exe on PATH.
set "WindowsSdkDir="
set "WindowsSDKVersion="
set "PATH=%MSVCBIN%;%PATH%"
set "http_proxy="
set "https_proxy="
set "HTTP_PROXY="
set "HTTPS_PROXY="
cd /d C:/Users/Administrator/WorkBuddy/2026-12-11-14-10-10/src
"%USERPROFILE%/.cargo/bin/cargo.exe" build --release --manifest-path libs/portable/Cargo.toml
echo CARGO_EXIT=%ERRORLEVEL%
exit /b %ERRORLEVEL%
