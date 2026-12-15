@echo off
chcp 65001 >nul
title 1211远程 - 停止全部服务
cd /d "%~dp0"

net session >nul 2>&1
if %errorlevel% neq 0 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

echo 正在停止 ID 服务、中继服务、账号服务...
echo （注意：停止后所有客户端都会显示“未就绪”，无法互相连接。）
echo.
powershell -NoProfile -ExecutionPolicy Bypass -Command "foreach($n in '1211Remote-Watchdog','1211Remote-Account','1211Remote-hbbr','1211Remote-hbbs'){ if(Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue){ Stop-ScheduledTask -TaskName $n } }; Get-Process hbbs,hbbr -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue; Get-CimInstance Win32_Process -Filter \"Name='node.exe'\" | Where-Object { $_.CommandLine -like '*server.mjs*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }; Write-Host '  已全部停止' -ForegroundColor Green"
echo.
pause
