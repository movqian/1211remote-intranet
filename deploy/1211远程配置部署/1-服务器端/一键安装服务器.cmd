@echo off
chcp 65001 >nul
title 1211远程 - 安装服务器
cd /d "%~dp0"

rem 需要管理员权限：不是管理员就自动申请提权后重开
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo 正在申请管理员权限，请在弹窗里点「是」...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

echo ============================================================
echo   1211远程 · 服务器端一键安装
echo   这台电脑将作为「服务器」：保存所有 ID、转发画面、提供账号。
echo   安装过程不联网，全程约 1 分钟。
echo ============================================================
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-server.ps1"
set RC=%errorlevel%

echo.
if %RC% neq 0 (
    echo [失败] 安装没有完成，请把上面的红字截图发给维护人员。
) else (
    echo [完成] 服务器已装好并已启动。按上面的提示记下「服务器地址」和「服务器公钥」。
)
echo.
pause
