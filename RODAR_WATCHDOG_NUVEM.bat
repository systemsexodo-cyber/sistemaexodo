@echo off
REM Roda o watchdog da nuvem local uma vez (recupera VM/servicos se caidos).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\watchdog_nuvem.ps1"
echo.
echo Verifique o log: %~dp0logs\watchdog_nuvem.log
pause