@echo off
setlocal
cd /d "%~dp0"
title MovieX

echo ==============================================
echo   MovieX - catalogo streaming
echo ==============================================
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0APP\update.ps1"

echo.
echo MovieX chiuso.
pause
