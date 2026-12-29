@echo off
setlocal EnableDelayedExpansion
set "print=<nul set /p="

:: --- Configuration ---
set "SSH_USER="
set "LOCAL_HOST="
set "LOCAL_PORT="
set "PUBLIC_HOST="
set "PUBLIC_SSH_PORT="
set "TUNNEL_PORT="
set /a EXIT_CODE=0

:: --- Optional argument to override SSH username ---
if not "%~1"=="" set "SSH_USER=%~1"

:: --- Menu ---
echo Select RDP connection (User: %SSH_USER%):
echo   [1] Local  (%LOCAL_HOST%)
echo   [2] Public (%PUBLIC_HOST%:%PUBLIC_SSH_PORT% -^> %LOCAL_HOST%:%TUNNEL_PORT%)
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
call "%~dp0wow-debian.bat" lan
goto connect

:public
set "HOST=localhost"
set "PORT=%TUNNEL_PORT%"
findstr /I /R /C:"^[^#]*[ \t]debian-tunnel\>" "%SystemRoot%\System32\drivers\etc\hosts" >nul && set "HOST=debian-tunnel"
call "%~dp0wow-debian.bat" wan

:: --- Check if an SSH tunnel is already listening on TUNNEL_PORT ---
netstat -ano | findstr /R /C:":%TUNNEL_PORT% .*LISTENING" >nul
if "%errorlevel%" equ "0" (
    echo.
    echo Existing tunnel detected on port %TUNNEL_PORT%! Reusing it...
    goto connect
)

echo.
echo Starting SSH tunnel to %SSH_USER%@%PUBLIC_HOST%:%PUBLIC_SSH_PORT%...
echo (Enter your SSH password in the new window, and keep it open while using RDP.)
start "SSH RDP Tunnel" cmd /c ssh -N -L %TUNNEL_PORT%:localhost:%LOCAL_PORT% -p %PUBLIC_SSH_PORT% %SSH_USER%@%PUBLIC_HOST%
echo.
echo Press any key ONCE you have entered your SSH password in the tunnel window...
pause >nul
goto connect

:connect
if not "%PORT%"=="" set "PORT=:%PORT%"

:: --- Create temp .rdp file to pre-fill the username ---
set "RDP_FILE=%TEMP%\debian_temp.rdp"
(
    echo full address:s:%HOST%%PORT%
    echo username:s:%SSH_USER%
    echo prompt for credentials:i:1
    echo authentication level:i:0
) > "%RDP_FILE%"

echo.
echo Connecting to %SSH_USER%@%HOST%%PORT%...
start /wait mstsc "%RDP_FILE%"
set /a EXIT_CODE=%errorlevel%
goto end

