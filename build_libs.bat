@echo off
setlocal
cd /d "%~dp0"

rem The tdsproto checkout this package links against: TDSPROTO_DIR if set,
rem else beside this repository or inside it.
if not defined TDSPROTO_DIR set "TDSPROTO_DIR=..\tdsproto"
if not exist "%TDSPROTO_DIR%\build.bat" set "TDSPROTO_DIR=..\..\tdsproto"
if not exist "%TDSPROTO_DIR%\build.bat" (
  echo build_libs.bat: no tdsproto checkout found; set TDSPROTO_DIR
  exit /b 1
)

call "%TDSPROTO_DIR%\build.bat"
if errorlevel 1 exit /b 1

if not exist lib\Windows_amd64 mkdir lib\Windows_amd64
copy /Y "%TDSPROTO_DIR%\build\tdsproto.lib" lib\Windows_amd64\tdsproto.lib
if errorlevel 1 exit /b 1

echo copied lib\Windows_amd64\tdsproto.lib
