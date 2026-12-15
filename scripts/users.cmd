@echo off
setlocal
rem 1211Remote account helper - add / reset / list accounts of the local account service.
rem Usage:
rem   users.cmd list
rem   users.cmd add <username> <password> [admin^|member]
rem   users.cmd reset <username> <new-password>
rem Notes: password must be at least 8 characters. The service keeps running while
rem        you change accounts; new/changed passwords take effect on next login.

set "ACCOUNT_DIR=C:/Users/Administrator/WorkBuddy/2026-12-11-14-10-10/account-server"
if not exist "%ACCOUNT_DIR%/server.mjs" (
  echo ERROR: account-server not found at %ACCOUNT_DIR%
  exit /b 1
)

set "CMD=%~1"
if /i "%CMD%"=="list" goto do_list
if /i "%CMD%"=="add" goto do_add
if /i "%CMD%"=="reset" goto do_reset
goto usage

:do_list
  cd /d "%ACCOUNT_DIR%"
  node server.mjs list-users
  exit /b %ERRORLEVEL%

:do_add
  if "%~2"=="" goto usage
  if "%~3"=="" goto usage
  set "ROLE=%~4"
  if "%ROLE%"=="" set "ROLE=member"
  cd /d "%ACCOUNT_DIR%"
  node server.mjs create-user "%~2" "%~3" %ROLE%
  exit /b %ERRORLEVEL%

:do_reset
  if "%~2"=="" goto usage
  if "%~3"=="" goto usage
  cd /d "%ACCOUNT_DIR%"
  node server.mjs set-password "%~2" "%~3"
  exit /b %ERRORLEVEL%

:usage
echo.
echo   1211Remote account helper
echo.
echo   users.cmd list
echo   users.cmd add ^<username^> ^<password^> [admin^|member]
echo   users.cmd reset ^<username^> ^<new-password^>
echo.
echo   password >= 8 chars; role defaults to member
echo.
exit /b 1
