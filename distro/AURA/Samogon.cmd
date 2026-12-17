@echo off
rem Samogon launcher for AURA: double-click, pick the game exe once, press the big button.
powershell -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0bin\samogon-launcher.ps1" %*
