@echo off
rem 1211Remote server launcher (compatibility shim).
rem
rem Since 2026-12-13 the services live in C:\ProgramData\1211Remote and are run
rem as SYSTEM scheduled tasks that start at boot:
rem
rem   1211Remote-hbbs      hbbs.exe -r 192.0.2.1:21117
rem   1211Remote-hbbr      hbbr.exe
rem   1211Remote-Account   node.exe server.mjs  (API 5180 + Pro layer 21114)
rem   1211Remote-Watchdog  every 5 min, restarts anything that died
rem
rem The copies under this deploy\ folder are a backup only. Running this script
rem just nudges the scheduled tasks, so it cannot start a second hbbs on UDP
rem 21116 (which would make client IDs flap).
call "C:\ProgramData\1211Remote\scripts\start-all.cmd"
