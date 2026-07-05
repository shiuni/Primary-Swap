:: PrimarySwapConfig.bat - launch the launcher config GUI
:: (builds PrimarySwap.exe on first run if it is missing)
@echo off
if not exist "%~dp0PrimarySwap.exe" call "%~dp0build.bat"
start "" /min powershell -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0src\PrimarySwapConfig.ps1"
