@echo off
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -STA -ExecutionPolicy RemoteSigned -File "%~dp0Open-100BCardsPanel.ps1" -CreateShortcut
if errorlevel 1 pause
