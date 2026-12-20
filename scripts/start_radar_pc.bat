@echo off
setlocal EnableDelayedExpansion
title PULSE-BARRIER Core Launcher
pushd "%~dp0.."
set "ROOT=%CD%"

echo ==============================================================
echo   PULSE-BARRIER CORE  ^|  TI IWR1843BOOST + DCA1000EVM
echo ==============================================================
echo.

set "PY_EXE="
set "PY_ARG="
if exist "%ROOT%\.venv\Scripts\python.exe" (
    set "PY_EXE=%ROOT%\.venv\Scripts\python.exe"
) else (
    where python >nul 2>nul
    if !errorlevel! equ 0 (
        set "PY_EXE=python"
    ) else (
        where py >nul 2>nul
        if !errorlevel! equ 0 (
            set "PY_EXE=py"
            set "PY_ARG=-3"
        )
    )
)

if "!PY_EXE!"=="" (
    echo [ERROR] Python 3.10+ not found on PATH. Install Python and retry.
    pause
    exit /b 1
)

"!PY_EXE!" !PY_ARG! -c "import fastapi, uvicorn, websockets, numpy, pydantic" >nul 2>nul
if !errorlevel! neq 0 (
    echo [SETUP] Installing dependencies from requirements.txt...
    "!PY_EXE!" !PY_ARG! -m pip install -r "%ROOT%\requirements.txt"
    if !errorlevel! neq 0 (
        echo [ERROR] pip install failed. Check internet connection and retry.
        pause
        exit /b 1
    )
)

echo Select Launch Mode:
echo   [1] Live Radar Hardware (50 Hz Through-Barrier)
echo   [2] Live Radar Hardware (100 Hz Cardiac)
echo   [3] Offline .bin Capture Replay
echo   [4] Probe LVDS Layout on .bin File
echo   [5] Server + Browser Simulator Only (No MATLAB Needed)
echo   [6] MATLAB Synthetic Simulation + Browser Monitor
echo   [0] Exit
set "MODE="
set /p "MODE=Enter selection [0-6]: "
if "!MODE!"=="" set "MODE=5"
if "!MODE!"=="0" exit /b 0

echo.
echo [1/2] Starting server on http://127.0.0.1:8000 ...
start "PULSE-BARRIER Core Server" cmd /k "cd /d ""%ROOT%\telemetry_server"" && ""!PY_EXE!"" !PY_ARG! core_server.py"
timeout /t 2 /nobreak >nul
start "" "http://127.0.0.1:8000"

if "!MODE!"=="5" (
    echo [2/2] Monitor opened in Simulator mode. Close the server window to stop.
    exit /b 0
)

echo [2/2] Launching MATLAB...
if "!MODE!"=="1" call "%ROOT%\scripts\start_matlab.bat" 1 high_res_50hz
if "!MODE!"=="2" call "%ROOT%\scripts\start_matlab.bat" 1 cardiac_100hz
if "!MODE!"=="3" call "%ROOT%\scripts\start_matlab.bat" 3 high_res_50hz
if "!MODE!"=="4" call "%ROOT%\scripts\start_matlab.bat" 4 high_res_50hz
if "!MODE!"=="6" call "%ROOT%\scripts\start_matlab.bat" 2 high_res_50hz
exit /b 0
