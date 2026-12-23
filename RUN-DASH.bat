@echo off
title Dash Miner
color 0B
mode con cols=150 lines=40
cd /d "%~dp0"
if not exist build\dashminer.exe (
    echo.
    echo      Miner is not built.
    echo.
    pause
    exit /b 1
)
:run
build\dashminer.exe
echo %DATE% %TIME% exit %ERRORLEVEL%>> build\exit.txt
echo.
echo      Process stopped. Exit code %ERRORLEVEL%.
echo      Restarting.
timeout /t 2 /nobreak >nul
goto run
