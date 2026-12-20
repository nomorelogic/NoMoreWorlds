@echo off
rem This Source Code Form is subject to the terms of the Mozilla Public
rem License, v. 2.0. If a copy of the MPL was not distributed with this
rem file, You can obtain one at https://mozilla.org/MPL/2.0/.
rem
rem Copyright (c) 2026 Basso Marcello (aka nomorelogic)
rem https://github.com/nomorelogic/NoMoreWorlds
rem
rem win_package.bat - builds the Windows release package
rem
rem Usage:
rem   win_package.bat
rem
rem Compiles the server (release, with win_build.bat: the fpc compiler is
rem set at the top of win_build.bat), then prepares in target\package\ and
rem compresses into target\:
rem   NoMoreWorlds-<version>-x86_64-win64-portable.zip   portable mode
rem
rem Differences from linux_package.sh:
rem - only the portable package (no system package for now);
rem - the viewer is NOT compiled: index.html and Viewer.js are copied as
rem   they are in git (compiled on Linux with compile.sh);
rem - README.txt and LEGGIMI.txt describe the install on Linux.
rem The zip is made with the tar.exe of Windows (Windows 10 1803 or later).

setlocal EnableExtensions

rem --- Path resolution, independent of where the script is run from ---
set "SCRIPT_DIR=%~dp0"
set "SCRIPT_DIR=%SCRIPT_DIR:~0,-1%"
for %%I in ("%SCRIPT_DIR%\..") do set "PROJECT_ROOT=%%~fI"

set "RES_DIR=%SCRIPT_DIR%\share\NoMoreWorlds"
set "LANG_DIR=%SCRIPT_DIR%\languages"
set "DEPLOY_DIR=%SCRIPT_DIR%\deploy"
set "VIEWER_DIR=%PROJECT_ROOT%\devtool\src\devclient_pas2js"
set "OUT_DIR=%SCRIPT_DIR%\target"
set "EXE_NAME=nomoreworlds-server.exe"
rem the same platform win_build.bat compiles for (static\x86_64-win64)
set "PLATFORM=x86_64-win64"

rem the tar.exe of Windows, not another one found in PATH (e.g. the GNU tar
rem of Git for Windows, which cannot create zip files)
set "TAR=%SystemRoot%\System32\tar.exe"
if not exist "%TAR%" (
  echo ERROR: tar.exe not found in %SystemRoot%\System32 ^(Windows 10 1803 or later needed^) 1>&2
  exit /b 1
)

rem --- Version from the source (NmzConfig.Release := '<version>';) ---
set "VERSION="
for /f "tokens=2 delims='" %%V in ('findstr /c:"NmzConfig.Release :=" "%SCRIPT_DIR%\src\main\pascal\NmWorlds.ServerUtils.pas"') do if not defined VERSION set "VERSION=%%V"
if not defined VERSION (
  echo ERROR: version not found in NmWorlds.ServerUtils.pas 1>&2
  exit /b 1
)
set "PORTABLE_NAME=NoMoreWorlds-%VERSION%-%PLATFORM%-portable"

if not exist "%VIEWER_DIR%\Viewer.js" (
  echo ERROR: viewer not found: %VIEWER_DIR%\Viewer.js 1>&2
  exit /b 1
)

rem --- Compilation ---
call "%SCRIPT_DIR%\win_build.bat" release || exit /b 1

rem --- Portable package: everything in one folder ---
rem etc\portable enables portable mode; the .mo files go in languages\
set "PKG_DIR=%OUT_DIR%\package\%PORTABLE_NAME%"
if exist "%OUT_DIR%\package\" rmdir /s /q "%OUT_DIR%\package"
for %%D in (bin share\NoMoreWorlds etc www languages) do mkdir "%PKG_DIR%\%%D" || goto :copy_failed

copy /y "%OUT_DIR%\%EXE_NAME%" "%PKG_DIR%\bin\" >nul || goto :copy_failed
rem resources: one folder per world kind (the folder decides the kind),
rem only its .json files; trash\ is never packaged
for /d %%K in ("%RES_DIR%\*") do (
  if /i not "%%~nxK"=="trash" if exist "%%K\*.json" (
    mkdir "%PKG_DIR%\share\NoMoreWorlds\%%~nxK" || goto :copy_failed
    copy /y "%%K\*.json" "%PKG_DIR%\share\NoMoreWorlds\%%~nxK\" >nul || goto :copy_failed
  )
)
copy /y "%SCRIPT_DIR%\NoMoreWorlds.cfg.example" "%PKG_DIR%\etc\" >nul || goto :copy_failed
copy /y "%SCRIPT_DIR%\etc\portable" "%PKG_DIR%\etc\" >nul || goto :copy_failed
copy /y "%LANG_DIR%\*.mo" "%PKG_DIR%\languages\" >nul || goto :copy_failed
copy /y "%VIEWER_DIR%\index.html" "%PKG_DIR%\www\" >nul || goto :copy_failed
copy /y "%VIEWER_DIR%\Viewer.js" "%PKG_DIR%\www\" >nul || goto :copy_failed
copy /y "%DEPLOY_DIR%\README.txt" "%PKG_DIR%\" >nul || goto :copy_failed
copy /y "%DEPLOY_DIR%\LEGGIMI.txt" "%PKG_DIR%\" >nul || goto :copy_failed
copy /y "%PROJECT_ROOT%\LICENSE" "%PKG_DIR%\" >nul || goto :copy_failed

rem --- Archive: -a picks the format from the extension (.zip) ---
set "ZIP_FILE=%OUT_DIR%\%PORTABLE_NAME%.zip"
if exist "%ZIP_FILE%" del /q "%ZIP_FILE%"
pushd "%OUT_DIR%\package"
"%TAR%" -a -c -f "%ZIP_FILE%" "%PORTABLE_NAME%"
if errorlevel 1 (
  popd
  echo ERROR: zip creation failed 1>&2
  exit /b 1
)
popd

echo ==^> Contents of %PORTABLE_NAME%.zip:
rem "call": without it cmd would strip the first and last double quote
for /f "delims=" %%F in ('call "%TAR%" -t -f "%ZIP_FILE%"') do echo       %%F
echo ==^> OK: %ZIP_FILE%
endlocal
exit /b 0

:copy_failed
echo ERROR: copy into %PKG_DIR% failed 1>&2
exit /b 1
