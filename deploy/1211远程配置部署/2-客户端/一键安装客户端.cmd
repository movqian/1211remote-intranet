@echo off
chcp 65001 >nul
title 1211远程 - 安装客户端
cd /d "%~dp0"

net session >nul 2>&1
if %errorlevel% neq 0 (
    echo 正在申请管理员权限，请在弹窗里点「是」...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

echo ============================================================
echo   1211远程 · 客户端一键安装
echo   装完这台电脑就能被别人远程控制，也能去控制别的电脑。
echo.
echo   服务器地址会从安装包根目录的 server.txt 读取。
if exist "%~dp0..\server.txt" (
    findstr /b /c:"ServerIP=" "%~dp0..\server.txt"
) else (
    echo   [注意] 找不到 server.txt，安装中会让你手动输入服务器 IP。
)
echo ============================================================
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-client.ps1"
set RC=%errorlevel%

echo.
if %RC% neq 0 (
    echo [失败] 安装没有完成，请把上面的红字截图发给维护人员。
) else (
    echo [完成] 客户端已装好。桌面会有「1211远程」图标，双击即可打开。
    echo        画面底部显示绿色 Ready 就代表连上服务器了。
)
echo.
pause
