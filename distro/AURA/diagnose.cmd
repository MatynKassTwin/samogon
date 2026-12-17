@echo off
rem Collects a diagnostics report and zip (read-only). Send the zip when asking for help.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0bin\aura-diag.ps1" -PackageRoot "%~dp0."
echo.
pause
