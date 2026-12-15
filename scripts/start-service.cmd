@echo off
rem Start the 1211Remote Windows service again.
rem Right-click -> Run as administrator, or it will re-launch itself elevated.

net session >nul 2>&1
if errorlevel 1 (
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)

echo Starting service 1211Remote ...
sc start 1211Remote
sc query 1211Remote | findstr /i "STATE"
pause
