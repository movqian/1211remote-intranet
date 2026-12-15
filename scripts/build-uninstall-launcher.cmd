@echo off
setlocal
rem 编译静默卸载启动器：GUI 子系统（无控制台）+ 清单要求管理员。
rem rustc 直接编译，不需要 cargo / MSVC 环境变量。
set "RUSTC=%USERPROFILE%\.cargo\bin\rustc.exe"
if not exist "%RUSTC%" set "RUSTC=rustc"
cd /d "%~dp0"

"%RUSTC%" -O --edition 2021 uninstall-launcher.rs -o ..\deploy\uninstall-1211remote.exe
if errorlevel 1 (
  echo BUILD FAILED
  exit /b 1
)
del /q ..\deploy\uninstall-1211remote.pdb >nul 2>&1
echo built: %~dp0..\deploy\uninstall-1211remote.exe
