@echo off
title Dash Miner Site
cd /d "%~dp0site"
echo Dash Miner site  http://127.0.0.1:18791
node server.mjs
pause
