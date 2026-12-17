@echo off
setlocal
title Larp - Optional: exclude the pipeline cache from Windows Defender (Run as Administrator)
set "LARP_ROOT=%~dp0"
if "%LARP_ROOT:~-1%"=="\" set "LARP_ROOT=%LARP_ROOT:~0,-1%"
set "DEFENDER_PS=%~dp02b-defender.ps1"

net session >nul 2>&1
if errorlevel 1 (
    echo ====================================================================
    echo  ERROR: Please right-click this file and choose:
    echo         "Run as administrator"
    echo ====================================================================
    echo.
    pause
    exit /b 1
)

echo ====================================================================
echo  OPTIONAL: Windows Defender exclusion for the compiled pipeline cache
echo ====================================================================
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%DEFENDER_PS%" -Action Show -PackageRoot "%LARP_ROOT%"
if errorlevel 1 (
    echo.
    echo  The folder setting is not allowed. Fix LARP_PIPELINE_CACHE_DIR and run this again.
    echo.
    pause
    exit /b 1
)
echo.
echo  The first start writes about 75,000 small files (2.5 GB) to that folder.
echo  Defender's real-time protection scans each one. Measured on a
echo  6-core PC it used about 4.5%% of all processor time during that
echo  first compilation, so expect a few percent at most.
echo.
echo  Only this one folder is excluded. It holds compiled shader data,
echo  no programs.
echo.
echo    [1] Add the exclusion
echo    [2] Remove the exclusion
echo    [3] Cancel
echo.
choice /c 123 /n /m "Press 1, 2 or 3: "
if errorlevel 3 exit /b 0
if errorlevel 2 (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%DEFENDER_PS%" -Action Remove -PackageRoot "%LARP_ROOT%"
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%DEFENDER_PS%" -Action Add -PackageRoot "%LARP_ROOT%"
)
if errorlevel 1 (
    echo  FAILED: Defender was not changed. See the message above.
) else (
    echo  Done.
)
echo.
pause
