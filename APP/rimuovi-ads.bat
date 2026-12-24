@echo off
cd /d "%~dp0"
title MovieX - Rimuovi blocco ads
echo Rimozione del blocco pubblicita' dal file hosts.
echo Verra' richiesto il privilegio di amministratore (conferma la finestra UAC).
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0hosts-block.ps1" -Remove
echo.
pause
