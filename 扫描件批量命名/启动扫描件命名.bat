@echo off
cd /d "%~dp0"
powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -File "%~dp0ScanRename.ps1"
if errorlevel 1 (
    echo.
    echo The tool did not open. See startup-error.log in this folder.
    pause
)
