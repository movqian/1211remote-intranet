@echo off
setlocal
rem 1211Remote portable packer: rename exe, rebuild packer with new icon, then pack.
set "SDK=C:/Program Files (x86)/Windows Kits/10"
set "SDKVER=10.0.26100.0"
set "MSVCBIN=C:/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Tools/MSVC/14.44.35207/bin/Hostx64/x64"
call "C:/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Auxiliary/Build/vcvars64.bat" >nul 2>&1
set "WindowsSdkDir="
set "WindowsSDKVersion="
set "PATH=%MSVCBIN%;%SDK%\bin\%SDKVER%\x64;%USERPROFILE%/.cargo/bin;%PATH%"
set "INCLUDE=%SDK%\Include\%SDKVER%\ucrt;%SDK%\Include\%SDKVER%\um;%SDK%\Include\%SDKVER%\shared;%INCLUDE%"
set "LIB=%SDK%\Lib\%SDKVER%\ucrt\x64;%SDK%\Lib\%SDKVER%\um\x64;%LIB%"
set "http_proxy="
set "https_proxy="
set "HTTP_PROXY="
set "HTTPS_PROXY="

set "REL=C:/1211Remote-build/repo/src/flutter/build/windows/x64/runner/Release"
rem 固定使用带 brotli 模块的 Python（默认 PATH 里的 python 可能没有 brotli）
set "PY=C:/Program Files/Python314/python.exe"

cd /d C:/1211Remote-build/repo/src

rem step 1: rename shipped executable to 1211Remote.exe
rem IMPORTANT: always prefer the freshly built rustdesk.exe; a stale 1211Remote.exe
rem from a previous run must never win, otherwise the new icon/dll is ignored.
if exist "%REL%\rustdesk.exe" (
  if exist "%REL%\1211Remote.exe" del /f /q "%REL%\1211Remote.exe"
  move /y "%REL%\rustdesk.exe" "%REL%\1211Remote.exe"
) else (
  if not exist "%REL%\1211Remote.exe" (
    echo ERROR: neither 1211Remote.exe nor rustdesk.exe found in Release folder
    exit /b 1
  )
)

rem step 2: rebuild the packer so the installer exe carries the new icon
if exist libs\portable\bin\x64\rc.exe goto packer_rc_ok
mkdir libs\portable\bin\x64 2>nul
copy /y "%MSVCBIN%\rc.exe" libs\portable\bin\x64\ >nul
copy /y "%MSVCBIN%\rcdll.dll" libs\portable\bin\x64\ >nul
:packer_rc_ok
cargo build --release --manifest-path libs/portable/Cargo.toml
if errorlevel 1 exit /b 1

rem step 3: pack (brotli comes from the local wheel installed earlier)
cd /d C:/1211Remote-build/repo/src/libs/portable
"%PY%" generate.py -f "%REL%" -o . -e "%REL%/1211Remote.exe"
if errorlevel 1 exit /b 1

cd /d C:/1211Remote-build/repo/src
rem IMPORTANT: the file name must NOT end with "install.exe". libs\portable\src\main.rs:286
rem treats *install.exe as "extract + run --install", and --install copies only the exe
rem and the top-level dlls into Program Files, leaving data\ behind -> the app starts and
rem exits immediately. Without the "install" suffix it extracts to %LOCALAPPDATA%\1211Remote
rem and runs there, which is the real portable behaviour.
rem deliver to the repo root, where the user picks the file up
if exist ..\1211Remote-1.5.9-portable.exe del ..\1211Remote-1.5.9-portable.exe
if exist 1211Remote-1.5.9-portable.exe del 1211Remote-1.5.9-portable.exe
if exist ..\1211Remote-1.5.9-install.exe del ..\1211Remote-1.5.9-install.exe
move /y target\release\rustdesk-portable-packer.exe ..\1211Remote-1.5.9-portable.exe
echo PACK_EXIT=%ERRORLEVEL%
exit /b %ERRORLEVEL%
