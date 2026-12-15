@echo off
rem 1211Remote hbbs (ID / signal server). Started by task 1211Remote-hbbs.
cd /d "C:\ProgramData\1211Remote\hbbs"
if not defined RUST_LOG set RUST_LOG=info
hbbs.exe -r 192.0.2.1:21117 >> "C:\ProgramData\1211Remote\logs\hbbs.log" 2>&1
