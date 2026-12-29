@echo off
setlocal EnableDelayedExpansion
set "print=<nul set /p="

:: --- Configuration ---
set "LOCAL_HOST="
set "LOCAL_PORT="
set "PUBLIC_HOST="
set "PUBLIC_PORT="
set /a EXIT_CODE=0

:: --- Menu ---
echo Select RDP connection:
echo   [1] Local  (%LOCAL_HOST%)
echo   [2] Public (%PUBLIC_HOST%:%PUBLIC_PORT%)
echo.
choice /c 12 /n /m "Press 1 or 2: "

if errorlevel 2 goto public
if errorlevel 1 goto local
set /a EXIT_CODE=1

:end
endlocal & exit /b %EXIT_CODE%

:local
set "HOST=%LOCAL_HOST%"
set "PORT=%LOCAL_PORT%"
call "%~dp0wow-debian.bat" lan
goto connect

:public
set "HOST=%PUBLIC_HOST%"
set "PORT=%PUBLIC_PORT%"
call "%~dp0wow-debian.bat" wan
goto connect

:connect
if not "%PORT%"=="" set "PORT=:%PORT%"
echo.
echo Connecting to %HOST%%PORT%...
start /wait mstsc /v:%HOST%%PORT%
set /a EXIT_CODE=%errorlevel%
goto end

