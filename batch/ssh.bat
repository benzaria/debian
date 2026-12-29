@echo off
setlocal EnableDelayedExpansion
set "print=<nul set /p="

:: --- Configuration ---
set "SSH_USER="
set "LOCAL_HOST="
set "LOCAL_PORT="
set "PUBLIC_HOST="
set "PUBLIC_PORT="
set /a EXIT_CODE=0

:: --- Optional argument to override SSH username ---
if not "%~1"=="" set "SSH_USER=%~1"

:: --- Menu ---
echo Select SSH connection (User: %SSH_USER%):
echo   [1] Local  (%SSH_USER%@%LOCAL_HOST%)
echo   [2] Public (%SSH_USER%@%PUBLIC_HOST%:%PUBLIC_PORT%)
echo.
choice /c 12 /n /m "Press 1 or 2 (Ctrl+C to cancel): "

if errorlevel 2 goto public
if errorlevel 1 goto local
set /a EXIT_CODE=1

:end
endlocal & exit /b %EXIT_CODE%

:local
set "HOST=%LOCAL_HOST%"
set "PORT=%LOCAL_PORT%"
goto connect

:public
set "HOST=%PUBLIC_HOST%"
set "PORT=%PUBLIC_PORT%"
goto connect

:connect
echo.
echo Connecting to %SSH_USER%@%HOST%:%PORT%...
ssh -p %PORT% %SSH_USER%@%HOST%
set /a EXIT_CODE=%errorlevel%
if %EXIT_CODE% equ 0 cls
goto end

