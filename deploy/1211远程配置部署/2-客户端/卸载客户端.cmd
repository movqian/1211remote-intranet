@echo off
chcp 65001 >nul
title 1211远程 - 卸载客户端
cd /d "%~dp0"

echo 即将卸载本机的「1211远程」客户端。
echo （卸载会删除程序、服务、开机自启、快捷方式；不会影响服务器和其他电脑）
echo.
choice /c YN /m "确定卸载吗"
if errorlevel 2 exit /b

set "LAUNCHER=%ProgramFiles%\1211Remote\uninstall-1211remote.exe"
if exist "%LAUNCHER%" (
    start "" "%LAUNCHER%"
) else (
    echo 没找到卸载程序，可能已经卸载过了。
    echo 如果「设置 → 应用」里还有 1211远程，点它的卸载项即可。
)
echo.
pause
