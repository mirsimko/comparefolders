@echo off
setlocal

rem --- locate PowerShell (prefer pwsh if available) ---
where pwsh >nul 2>nul
if %errorlevel%==0 (
  set "PS=pwsh"
) else (
  set "PS=powershell"
)

rem --- path to the PS1 (same folder as this .bat) ---
set "SCRIPT=%~dp0Compare-FoldersChecksum.ps1"
if not exist "%SCRIPT%" (
  echo Could not find "%SCRIPT%".
  echo Make sure this .bat is in the same folder as Compare-FoldersChecksum.ps1
  pause
  exit /b 1
)

echo ===============================
echo   Recursive folder comparer
echo ===============================
echo.
set /p "PATH1=Enter Path1: "
set /p "PATH2=Enter Path2: "
echo.

rem Use CPU count as throttle; PS7 will parallelize, PS5.1 will just run sequentially.
set "THROTTLE=%NUMBER_OF_PROCESSORS%"

"%PS%" -NoLogo -NoProfile -ExecutionPolicy Bypass ^
  -File "%SCRIPT%" ^
  -Path1 "%PATH1%" -Path2 "%PATH2%" ^
  -Algorithm MD5 ^
  -UseFingerprint ^
  -Quiet

echo.
pause
endlocal

