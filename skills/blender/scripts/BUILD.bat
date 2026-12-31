@echo off
chcp 65001 >nul
rem Drop a .py script (or a .glb model) on this file: it runs Blender without a window.
rem   .py script    -> the script is run
rem   .glb model    -> check + sheet of pictures beside the model
setlocal
if "%~1"=="" (
  echo Drop a .py script or a .glb model on this file.
  pause
  exit /b 1
)
set "BLENDER="
for /d %%D in ("%ProgramFiles%\Blender Foundation\Blender*") do if exist "%%D\blender.exe" set "BLENDER=%%D\blender.exe"
if not defined BLENDER for /d %%D in ("%ProgramFiles(x86)%\Steam\steamapps\common\Blender*") do if exist "%%D\blender.exe" set "BLENDER=%%D\blender.exe"
if not defined BLENDER for /f "delims=" %%B in ('where blender 2^>nul') do set "BLENDER=%%B"
if not defined BLENDER (
  echo Blender not found. Install it from blender.org, or write its path in this file.
  pause
  exit /b 1
)
echo Blender: %BLENDER%
cd /d "%~dp1"
set "LOG=%~dpn1_build.log"
if /i "%~x1"==".py" (
  "%BLENDER%" --background --factory-startup --python-exit-code 1 --python "%~f1" > "%LOG%" 2>&1
) else (
  "%BLENDER%" --background --factory-startup --python "%~dp0preview.py" -- "%~f1" "%~dpn1_preview.png" --check --scale-figure > "%LOG%" 2>&1
)
findstr /C:"[OK]" /C:"DEFECT" /C:"NOTE" /C:"RESULT" /C:"Size" /C:"Triangles" /C:"Error" /C:"Traceback" "%LOG%"
echo.
echo Done. The details are in "%LOG%"
pause
