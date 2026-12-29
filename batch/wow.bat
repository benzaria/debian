@echo off
setlocal EnableDelayedExpansion
set "print=<nul set /p="

set "MAC="
set "LOCAL_HOST="
set "PUBLIC_HOST="
set "LOCAL_PORT="
set "PUBLIC_PORT="
set "MAX_WAIT=30"
set /a EXIT_CODE=0

:: --- Optional argument to override choice ---
if /I "%~1"=="lan" goto local
if /I "%~1"=="wan" goto public
if not "%~1"=="" (
    echo Invalid argument: "%~1". Usage: %~nx0 [lan^|wan]
    set /a EXIT_CODE=1
    goto end
)

:: --- Menu ---
echo Select Wake-On type:
echo   [1] LAN (%LOCAL_HOST%)
echo   [2] WAN (%PUBLIC_HOST%)
echo.
choice /c 12 /n /m "Press 1 or 2 (Ctrl+C to cancel): "

if errorlevel 2 goto public
if errorlevel 1 goto local
set /a EXIT_CODE=1

:end
endlocal & exit /b %EXIT_CODE%

:local
set "WOT=LAN"
set "HOST=%LOCAL_HOST%"
set "PORT=%LOCAL_PORT%"
goto connect

:public
set "WOT=WAN"
set "HOST=%PUBLIC_HOST%"
set "PORT=%PUBLIC_PORT%"
goto connect

:connect
echo.
echo Sending Wake-On-%WOT% magic packet to %HOST%:%PORT%...
powershell -nop -c ^
    "$bypes='%MAC%' -split '[-:]' | %% {[byte]('0x'+$_)};" ^
    "$packet=[byte[]](,0xFF*6)+($bypes*16);" ^
    "$udp=New-Object System.Net.Sockets.UdpClient;" ^
    "$udp.Connect('%HOST%', %PORT%);" ^
    "[void]$udp.Send($packet, $packet.Length);" ^
    "$udp.Close()"
    
set EXIT_CODE=%errorlevel%
if %EXIT_CODE% neq 0 goto end
echo Waiting for %HOST% to respond (max %MAX_WAIT%s)...
set /a COUNT=0

:wait_loop
ping -n 1 -w 1000 %HOST% | findstr /I "TTL="
if "%errorlevel%" equ "0" (
    echo.
    echo %HOST% is ONLINE! ^(after %COUNT%s^)
    set /a EXIT_CODE=0
    goto end
)

set /a COUNT+=1
if %COUNT% geq %MAX_WAIT% (
    echo.
    echo Timed out waiting for %HOST% after %MAX_WAIT%s.
    set /a EXIT_CODE=1
    goto end
)

%print% "."
timeout /t 1 /nobreak >nul
goto wait_loop

