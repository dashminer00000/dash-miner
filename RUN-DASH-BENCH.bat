@echo off
title Dash Miner
cd /d "%~dp0"
if not exist build\dashminer.exe (
    echo Miner is not built. Run build.bat first.
    pause
    exit /b 1
)
build\dashminer.exe
echo.
echo Miner stopped. Exit code %ERRORLEVEL%.
pause
