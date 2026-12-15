@echo off
rem DEPRECATED 2026-12-13: account service now runs as SYSTEM task "1211Remote-Account"
rem from C://ProgramData//1211Remote//account. See deploy\start-all.cmd and deploy\README.md.
echo This launcher is retired, use: schtasks-free start via ProgramData\scripts\start-all.cmd
exit /b 1
