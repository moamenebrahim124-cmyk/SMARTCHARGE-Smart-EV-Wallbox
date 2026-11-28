@echo off
REM ===========================================================================
REM  SMARTCHARGE - start the demo backend on this laptop (defense / live demo)
REM  Double-click, or run from a terminal:  start_demo.bat  [--reset] [--simulate-actions]
REM
REM  AI key: set it in THIS window BEFORE starting (never stored in any file):
REM      set GEMINI_API_KEY=your-key
REM  Without a key, or without internet, the backend starts with "AI OFFLINE"
REM  and the app answers with its Offline AI (clearly marked).
REM ===========================================================================
setlocal
cd /d "%~dp0"
if exist "cloud\scripts\demo_server.mjs" (set "BACKEND=cloud") else (set "BACKEND=Backend\cloud")
if not exist "%BACKEND%\scripts\demo_server.mjs" (
  echo ERROR: backend folder not found next to this script.
  pause
  exit /b 1
)
where node >nul 2>nul
if errorlevel 1 (
  echo ERROR: Node.js is not installed. Install Node.js 22 LTS, then run this again.
  pause
  exit /b 1
)
if not exist "%BACKEND%\node_modules" (
  echo First start: installing backend packages ^(needs internet once^)...
  pushd "%BACKEND%"
  call npm ci --no-audit --no-fund
  popd
)
title SmartCharge demo backend
node "%BACKEND%\scripts\demo_server.mjs" %*
echo.
echo Backend stopped.
pause
