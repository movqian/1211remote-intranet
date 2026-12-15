@echo off
rem 1211Remote hbbr (relay). Started by task 1211Remote-hbbr.
cd /d "C:\ProgramData\1211Remote\hbbs"
hbbr.exe >> "C:\ProgramData\1211Remote\logs\hbbr.log" 2>&1
