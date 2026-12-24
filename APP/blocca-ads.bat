@echo off
cd /d "%~dp0"
title MovieX - Blocco ads
echo Blocco delle pubblicita' a livello di sistema (file hosts).
echo Verra' richiesto il privilegio di amministratore (conferma la finestra UAC).
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0hosts-block.ps1"
echo.
pause
