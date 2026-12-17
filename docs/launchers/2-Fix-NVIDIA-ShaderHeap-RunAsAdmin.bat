@echo off
setlocal
title Larp - Step 2: Fix NVIDIA Shader Heap (Run as Administrator)
set "LARP_ROOT=%~dp0"
if "%LARP_ROOT:~-1%"=="\" set "LARP_ROOT=%LARP_ROOT:~0,-1%"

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
echo  STEP 2: Set NVIDIA Driver Shader Heap for larp.exe (prevents 0x887A0005)
echo ====================================================================
echo.
echo  Choose your GPU VRAM size:
echo    [1] 2048 MiB - 12 GB+ VRAM (RTX 3060 12GB, 4070/4080/4090, 5070/5080/5090)
echo    [2] 1024 MiB -  8-10 GB VRAM (RTX 3070, 3080 10GB, 4060/4060 Ti 8GB)
echo.
choice /c 12 /n /m "Press 1 or 2: "
if errorlevel 2 (
    set "HEAP_MB=1024"
) else (
    set "HEAP_MB=2048"
)

rem This window is elevated: only run the exe inside this package folder, and show its SHA-256 first.
set "LARP_EXE=%LARP_ROOT%\bin\larp.exe"
if not exist "%LARP_EXE%" (
    echo ERROR: bin\larp.exe not found in this package folder.
    pause
    exit /b 1
)
for %%I in ("%LARP_EXE%") do (
    set "LARP_EXE_DIR=%%~dpI"
    set "LARP_EXE=%%~fI"
)
if /i not "%LARP_EXE_DIR%"=="%LARP_ROOT%\bin\" (
    echo ERROR: the executable is not inside the package folder.
    pause
    exit /b 1
)
set "LARP_SHA="
for /f "skip=1 delims=" %%H in ('certutil -hashfile "%LARP_EXE%" SHA256 ^| findstr /v /c:"hash" /c:"CertUtil"') do if not defined LARP_SHA set "LARP_SHA=%%H"
set "LARP_SHA=%LARP_SHA: =%"
echo.
echo About to run as administrator:
echo   "%LARP_EXE%"
echo   SHA-256: %LARP_SHA%
echo Compare this SHA-256 with the one in the release notes. If it differs, press N.
choice /c YN /n /m "Continue? [Y/N]: "
if errorlevel 2 exit /b 1

echo.
echo Applying NVIDIA profile (%HEAP_MB% MiB) to "%LARP_EXE%"...
"%LARP_EXE%" nv-profile --mb %HEAP_MB%
echo.
echo Verifying current status:
"%LARP_EXE%" nv-profile
echo.
echo Done! Now launch one of the Play .bat files normally (NOT as administrator).
echo.
pause