@echo off
setlocal EnableDelayedExpansion
title PULSE-BARRIER Core MATLAB
pushd "%~dp0.."
set "ROOT=%CD%"

set "MODE=%~1"
set "PROF=%~2"
set "LAYOUT=%~3"

if "!MODE!"=="" (
    set "MATLAB_CMD=run_core"
) else if "!PROF!"=="" (
    set "MATLAB_CMD=run_core(!MODE!)"
) else if "!LAYOUT!"=="" (
    set "MATLAB_CMD=run_core(!MODE!, '!PROF!')"
) else (
    set "MATLAB_CMD=run_core(!MODE!, '!PROF!', '!LAYOUT!')"
)

set "RUN_DIR=%ROOT%\radar_matlab"
set "RUN_DIR_ESC=!RUN_DIR:'=''!"
set "MATLAB_FULL=cd('!RUN_DIR_ESC!'); !MATLAB_CMD!;"

where matlab >nul 2>nul
if !errorlevel! equ 0 (
    start "" matlab -nosplash -r "!MATLAB_FULL!"
    exit /b 0
)

for %%V in (R2026b R2026a R2025b R2025a R2024b R2024a R2023b) do (
    if exist "C:\Program Files\MATLAB\%%V\bin\matlab.exe" (
        start "" "C:\Program Files\MATLAB\%%V\bin\matlab.exe" -nosplash -r "!MATLAB_FULL!"
        exit /b 0
    )
)

echo [ERROR] MATLAB not found on PATH or under C:\Program Files\MATLAB.
echo Open MATLAB manually, cd to "!RUN_DIR!", and run: run_core
pause
exit /b 1
