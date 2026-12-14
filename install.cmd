@echo off
REM Обёртка для запуска установщика из cmd.
REM Все аргументы передаются в install.ps1 как есть.
powershell -NoProfile -File "%~dp0install.ps1" %*
pause
