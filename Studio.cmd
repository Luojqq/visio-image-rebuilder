@echo off
setlocal
cd /d "%~dp0"
set "PY=python"
if exist "outputs\parser-env\Scripts\python.exe" set "PY=outputs\parser-env\Scripts\python.exe"
if exist ".venv\Scripts\python.exe" set "PY=.venv\Scripts\python.exe"
"%PY%" scripts\studio_server.py %*
if errorlevel 1 (
    echo Check Python and install requirements.txt with pip.
    pause
)
