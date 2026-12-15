@echo off
rem Stop the 1211Remote Windows service (the background process that keeps this
rem machine reachable even when nobody is logged in).
rem
rem The tray menu item "Stop service" asks for elevation through the app; if that
rem prompt never shows up, this script does the same thing directly.
rem Right-click -> Run as administrator, or it will re-launch itself elevated.

net session >nul 2>&1
if errorlevel 1 (
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)

echo Stopping service 1211Remote ...
sc stop 1211Remote
sc query 1211Remote | findstr /i "STATE"
echo.
echo Service stopped. The desktop app keeps working until it is closed;
echo clients can no longer reach this machine until the service is started again.
echo Use start-service.cmd to bring it back.
pause
