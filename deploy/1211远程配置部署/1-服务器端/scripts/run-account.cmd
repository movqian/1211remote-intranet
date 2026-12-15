@echo off
rem 1211Remote account service (API + admin console). Started by task 1211Remote-Account.
cd /d "C:\ProgramData\1211Remote\account"
if not exist "data" mkdir "data"
set NODE_EXE=C:\ProgramData\1211Remote\runtime\node.exe
if not exist "%NODE_EXE%" set NODE_EXE=node.exe
"%NODE_EXE%" server.mjs >> "C:\ProgramData\1211Remote\logs\account.log" 2>&1
