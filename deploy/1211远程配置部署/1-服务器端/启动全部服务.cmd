@echo off
chcp 65001 >nul
title 1211远程 - 启动全部服务
cd /d "%~dp0"

net session >nul 2>&1
if %errorlevel% neq 0 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

echo 正在启动 ID 服务、中继服务、账号服务...
powershell -NoProfile -ExecutionPolicy Bypass -Command "foreach($n in '1211Remote-hbbs','1211Remote-hbbr','1211Remote-Account','1211Remote-Watchdog'){ if(Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue){ Start-ScheduledTask -TaskName $n; Write-Host ('  已启动 ' + $n) -ForegroundColor Green } else { Write-Host ('  未注册 ' + $n) -ForegroundColor Yellow } }"
echo.
echo 想确认是否真的起来了，运行「检查服务器状态.cmd」。
echo.
pause
