@echo off
rem Idempotent starter for all three components. Runs from task 1211Remote-Watchdog
rem every 5 minutes and once at logon. Port check first: a second hbbs would share
rem UDP 21116 and make client IDs flap.
rem Uses Start-ScheduledTask (not schtasks) so the child process is owned by the
rem scheduler instead of this cmd's process tree.
setlocal
netstat -an | findstr ":5180" | findstr "LISTENING" >nul 2>&1
if errorlevel 1 powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-ScheduledTask -TaskName '1211Remote-Account'" >nul 2>&1
netstat -an | findstr ":21116" | findstr "LISTENING" >nul 2>&1
if errorlevel 1 powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-ScheduledTask -TaskName '1211Remote-hbbs'" >nul 2>&1
netstat -an | findstr ":21117" | findstr "LISTENING" >nul 2>&1
if errorlevel 1 powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-ScheduledTask -TaskName '1211Remote-hbbr'" >nul 2>&1
endlocal
