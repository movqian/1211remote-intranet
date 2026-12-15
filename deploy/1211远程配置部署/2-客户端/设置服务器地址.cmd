@echo off
chcp 65001 >nul
title 1211远程 - 设置服务器地址
cd /d "%~dp0"

net session >nul 2>&1
if %errorlevel% neq 0 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

echo 这个操作会把本机客户端指向我们自己的服务器（写在 server.txt 里）。
echo 换服务器、或客户端显示连不上时，重新运行一次本脚本即可。
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0set-server.ps1" -AllUsers
set RC=%errorlevel%
echo.
if %RC% neq 0 (
    echo [失败] 设置没有完成，请把上面的红字截图发给维护人员。
) else (
    echo [完成] 请重新双击桌面的「1211远程」图标。
)
echo.
pause
