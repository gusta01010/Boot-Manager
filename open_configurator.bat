@echo off
set "PS1_PATH=%~dp0configurator_gui.ps1"
if not exist "%PS1_PATH%" (
    echo Error: configurator_gui.ps1 not found in %~dp0
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', ([char]34 + $env:PS1_PATH + [char]34) -ErrorAction Stop } catch { Write-Host $_.Exception.Message -ForegroundColor Red; pause }"
