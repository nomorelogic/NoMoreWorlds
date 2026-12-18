@echo off
rem This Source Code Form is subject to the terms of the Mozilla Public
rem License, v. 2.0. If a copy of the MPL was not distributed with this
rem file, You can obtain one at https://mozilla.org/MPL/2.0/.
rem
rem Copyright (c) 2026 Basso Marcello (aka nomorelogic)
rem https://github.com/nomorelogic/NoMoreWorlds
rem
rem win_build.bat - compiles the game server on Windows (Free Pascal + mORMot2)
rem
rem Windows equivalent of unix_build.sh: same profiles, same compiler options,
rem same folders. If one changes, the other must change too.
rem
rem Usage:
rem   win_build.bat            asks "Build in debug mode (Y/n)?": Y (or Enter) = debug,
rem                            n = default build
rem   win_build.bat debug      build with debug symbols/checks and -dNMZ_DEBUG
rem   win_build.bat release    optimized build for release
rem
rem Note: unlike unix_build.sh, without an argument it always asks (cmd cannot
rem tell whether there is a terminal); in a pipeline pass the profile.
rem
rem Requirements: mORMot2 is included in the repository, static libraries
rem too (mormot2\vendor\mORMot2\static\: x86_64-win64\ and delphi\ are used
rem on Windows): nothing to download.

setlocal EnableExtensions

rem ===== Settings: edit here ==============================================
rem Set ONE of the two: FPC or LAZARUS_DIR. If FPC is set, LAZARUS_DIR is
rem ignored.

rem 1) the fpc compiler to use
set "FPC="
rem set "FPC=C:\fpc\3.2.2\bin\x86_64-win64\fpc.exe"

rem 2) or the Lazarus installation folder: fpc is then the one set in the
rem    Lazarus options (Tools > Options > Environment > Compiler path), read
rem    from environmentoptions.xml in the Lazarus configuration folder (the
rem    --pcp of lazarus.cfg if present, e.g. fpcupdeluxe, otherwise
rem    %LOCALAPPDATA%\lazarus)
set "LAZARUS_DIR="
rem set "LAZARUS_DIR=C:\lazarus"
rem ========================================================================

rem --- Path resolution, independent of where the script is run from ---
set "SCRIPT_DIR=%~dp0"
set "SCRIPT_DIR=%SCRIPT_DIR:~0,-1%"
for %%I in ("%SCRIPT_DIR%\..") do set "PROJECT_ROOT=%%~fI"

set "MORMOT_SRC=%PROJECT_ROOT%\mormot2\vendor\mORMot2\src"
set "SHARED_SRC=%PROJECT_ROOT%\SharedSources"
set "MAIN_SRC_DIR=%SCRIPT_DIR%\src\main\pascal"
rem world kinds (NoMoreZombies.*, ...)
set "GAMES_SRC_DIR=%MAIN_SRC_DIR%\games"
set "MAIN_SOURCE=%MAIN_SRC_DIR%\ServerMain.pas"

set "OUT_DIR=%SCRIPT_DIR%\target"
set "UNITS_DIR=%OUT_DIR%\units"
set "EXE_NAME=nomoreworlds-server.exe"

set "PROFILE=%~1"

if not "%PROFILE%"=="" goto :profile_chosen
set "ANSWER="
set /p "ANSWER=Build in debug mode (Y/n)? "
if not defined ANSWER set "PROFILE=debug"
if defined ANSWER if /i "%ANSWER:~0,1%"=="y" set "PROFILE=debug"
:profile_chosen

rem --- fpc compiler: the one set by hand at the top, otherwise Lazarus' one ---
if not defined FPC call :fpc_from_lazarus || exit /b 1
if not exist "%FPC%" goto :err_fpc_missing

rem --- mORMot2 subfolders actually used by the server (same list as unix_build.sh) ---
for %%P in (core net db rest orm lib crypt) do (
  if not exist "%MORMOT_SRC%\%%P\" (
    echo ERROR: mORMot2 folder not found: %MORMOT_SRC%\%%P 1>&2
    echo        mORMot2 is part of the repository: restore mormot2\vendor\mORMot2 1>&2
    exit /b 1
  )
)

if not exist "%MAIN_SOURCE%" (
  echo ERROR: main source not found: %MAIN_SOURCE% 1>&2
  exit /b 1
)

if not exist "%UNITS_DIR%\" mkdir "%UNITS_DIR%"

rem --- Cleanup of the project's compiled units ---
rem FPC recompiles a unit only when its source changes, not when the options
rem change: only the compiled files of the project's units are deleted (see
rem unix_build.sh), the mORMot ones stay.
for %%S in ("%MAIN_SRC_DIR%\*.pas" "%MAIN_SRC_DIR%\*.pp" "%GAMES_SRC_DIR%\*.pas" "%GAMES_SRC_DIR%\*.pp" "%SHARED_SRC%\*.pas" "%SHARED_SRC%\*.pp") do (
  if exist "%UNITS_DIR%\%%~nS.*" del /q "%UNITS_DIR%\%%~nS.*"
)

rem --- Static libraries folder for the compiler's platform (e.g. x86_64-win64) ---
set "TARGET_CPU="
set "TARGET_OS="
for /f "usebackq delims=" %%T in (`call "%FPC%" -iTP`) do set "TARGET_CPU=%%T"
for /f "usebackq delims=" %%T in (`call "%FPC%" -iTO`) do set "TARGET_OS=%%T"
set "STATIC_DIR=%MORMOT_SRC%\..\static\%TARGET_CPU%-%TARGET_OS%"

if not exist "%STATIC_DIR%\" (
  echo ERROR: mORMot2 static libraries not found: %STATIC_DIR% 1>&2
  echo        they are part of the repository: check that mormot2\vendor\mORMot2 is complete 1>&2
  exit /b 1
)

rem --- Unit (-Fu) and include (-Fi) paths ---
set "PATH_FLAGS="
for %%P in (core net db rest orm lib crypt) do call :add_mormot_path %%P
set PATH_FLAGS=%PATH_FLAGS% "-Fu%SHARED_SRC%" "-Fi%SHARED_SRC%"
set PATH_FLAGS=%PATH_FLAGS% "-Fu%MAIN_SRC_DIR%"
rem games: NmWorlds.inc is in MAIN_SRC_DIR, hence the -Fi
set PATH_FLAGS=%PATH_FLAGS% "-Fu%GAMES_SRC_DIR%" "-Fi%MAIN_SRC_DIR%"
set PATH_FLAGS=%PATH_FLAGS% "-Fl%STATIC_DIR%"

rem --- Compiler options: same as unix_build.sh and the build modes of ServerMain.lpi ---
set "COMPILER_OPTS=-Mobjfpc -Scghi -Cg -O1"

if "%PROFILE%"=="debug" goto :profile_debug
if "%PROFILE%"=="release" goto :profile_release
if "%PROFILE%"=="" goto :profile_default
echo Unknown profile: '%PROFILE%' (valid values: debug, release) 1>&2
exit /b 1

:profile_debug
rem NMZ_DEBUG: debug-only features, see NmWorlds.inc
set "COMPILER_OPTS=%COMPILER_OPTS% -Sa -CirotR -gw3 -gl -gh -gt -dNMZ_DEBUG"
set "PROFILE_NAME=debug"
goto :profile_done

:profile_release
rem -B: in release everything is recompiled, mORMot included (see unix_build.sh)
set "COMPILER_OPTS=%COMPILER_OPTS% -O3 -CX -XX -Xs -B"
set "PROFILE_NAME=release"
goto :profile_done

:profile_default
set "COMPILER_OPTS=%COMPILER_OPTS% -g -gl"
set "PROFILE_NAME=default"

:profile_done

echo ==^> Compiling %EXE_NAME% (profile: %PROFILE_NAME%)
echo ==^> fpc: %FPC%
echo ==^> mORMot2 from: %MORMOT_SRC%
echo ==^> SharedSources from: %SHARED_SRC%

"%FPC%" %COMPILER_OPTS% "-FE%OUT_DIR%" "-FU%UNITS_DIR%" %PATH_FLAGS% "-o%EXE_NAME%" "%MAIN_SOURCE%"
if errorlevel 1 (
  echo ERROR: compilation failed 1>&2
  exit /b 1
)

echo ==^> OK: %OUT_DIR%\%EXE_NAME%

rem --- Translations (i18n), same pipeline as unix_build.sh ---
rem   .rsj -rstconv- ServerMain.pot -msgmerge- ServerMain.LANG.po -msgfmt- .mo
rem Without the gettext tools (msgmerge, msgfmt) the build does not fail:
rem it warns and leaves the .mo files as they are.
set "LANG_DIR=%SCRIPT_DIR%\languages"
set "RSJ_FILE=%UNITS_DIR%\NmWorlds.I18n.rsj"
set "POT_FILE=%LANG_DIR%\ServerMain.pot"

rem rstconv from the same FPC used to compile, otherwise the one in PATH
set "RSTCONV="
for %%D in ("%FPC%") do if exist "%%~dpDrstconv.exe" set "RSTCONV=%%~dpDrstconv.exe"
if not defined RSTCONV for /f "delims=" %%F in ('where rstconv 2^>nul') do if not defined RSTCONV set "RSTCONV=%%F"

if not exist "%RSJ_FILE%" (
  echo ==^> i18n: %RSJ_FILE% not found, translations not updated 1>&2
  goto :end
)
if not defined RSTCONV (
  echo ==^> i18n: rstconv not found, translations not updated 1>&2
  goto :end
)

if not exist "%LANG_DIR%\" mkdir "%LANG_DIR%"
"%RSTCONV%" -c UTF-8 -i "%RSJ_FILE%" -o "%POT_FILE%"
if errorlevel 1 (
  echo ==^> i18n: rstconv failed, translations not updated 1>&2
  goto :end
)
echo ==^> i18n: updated %POT_FILE%

where msgmerge >nul 2>&1 || goto :no_gettext
where msgfmt >nul 2>&1 || goto :no_gettext

for %%P in ("%LANG_DIR%\ServerMain.*.po") do (
  msgmerge --quiet --update --backup=none "%%~fP" "%POT_FILE%"
  msgfmt --check -o "%%~dpnP.mo" "%%~fP"
  echo ==^> i18n: %%~nxP -^> %%~nP.mo
)
goto :end

:no_gettext
echo ==^> i18n: msgmerge/msgfmt not found (gettext), .po and .mo not updated 1>&2
goto :end

rem --- Subroutine: adds -Fu and -Fi for one mORMot2 subfolder ---
:add_mormot_path
set PATH_FLAGS=%PATH_FLAGS% "-Fu%MORMOT_SRC%\%~1" "-Fi%MORMOT_SRC%\%~1"
exit /b 0

rem --- Subroutine: sets FPC from the Lazarus options (environmentoptions.xml) ---
:fpc_from_lazarus
if not defined LAZARUS_DIR goto :err_no_lazarus_dir
if "%LAZARUS_DIR:~-1%"=="\" set "LAZARUS_DIR=%LAZARUS_DIR:~0,-1%"
if not exist "%LAZARUS_DIR%\lazarus.exe" goto :err_bad_lazarus_dir

rem Lazarus configuration folder: the --pcp (or --primary-config-path) of
rem lazarus.cfg if present, otherwise the default one
set "LAZ_CFG_DIR=%LOCALAPPDATA%\lazarus"
if exist "%LAZARUS_DIR%\lazarus.cfg" for /f "usebackq tokens=1,* delims==" %%A in ("%LAZARUS_DIR%\lazarus.cfg") do (
  if /i "%%A"=="--pcp" set "LAZ_CFG_DIR=%%~B"
  if /i "%%A"=="--primary-config-path" set "LAZ_CFG_DIR=%%~B"
)
set "ENV_OPTS=%LAZ_CFG_DIR%\environmentoptions.xml"
if not exist "%ENV_OPTS%" goto :err_no_env_opts

rem the line is <CompilerFilename Value="..."/>: the value is the 2nd
rem token when splitting on the double quotes
for /f tokens^=2^ delims^=^" %%V in ('findstr /i /c:"<CompilerFilename " "%ENV_OPTS%"') do if not defined FPC set "FPC=%%V"
if not defined FPC goto :err_no_compiler_filename

rem macros used by Lazarus in the compiler path (the substitution is case
rem insensitive, e.g. $(Lazarusdir)); $(LazarusDir) ends with "\" in Lazarus
setlocal EnableDelayedExpansion
set "FPC=!FPC:$(LazarusDir)\=%LAZARUS_DIR%\!"
set "FPC=!FPC:$(LazarusDir)=%LAZARUS_DIR%\!"
set "FPC=!FPC:$(FPCTargetCPU)=x86_64!"
set "FPC=!FPC:$(FPCTargetOS)=win64!"
if "!FPC:$(FPCVer)=!"=="!FPC!" goto :fpcver_done
set "FPCVER="
for /d %%D in ("%LAZARUS_DIR%\fpc\*") do if not defined FPCVER set "FPCVER=%%~nxD"
if defined FPCVER for %%W in ("!FPCVER!") do set "FPC=!FPC:$(FPCVer)=%%~W!"
:fpcver_done
endlocal & set "FPC=%FPC%"

if not "%FPC:$(=%"=="%FPC%" goto :err_fpc_macro
exit /b 0

rem --- Errors on the fpc lookup (they end the script) ---
:err_no_lazarus_dir
echo ERROR: neither FPC nor LAZARUS_DIR is set: set one of them at the top of win_build.bat 1>&2
exit /b 1

:err_bad_lazarus_dir
echo ERROR: lazarus.exe not found in LAZARUS_DIR: %LAZARUS_DIR% 1>&2
exit /b 1

:err_no_env_opts
echo ERROR: Lazarus options not found: %ENV_OPTS% 1>&2
echo        set FPC by hand at the top of win_build.bat 1>&2
exit /b 1

:err_no_compiler_filename
echo ERROR: no CompilerFilename in %ENV_OPTS% 1>&2
echo        set FPC by hand at the top of win_build.bat 1>&2
exit /b 1

:err_fpc_macro
echo ERROR: unresolved macro in the Lazarus compiler path: %FPC% 1>&2
echo        set FPC by hand at the top of win_build.bat 1>&2
exit /b 1

:err_fpc_missing
echo ERROR: fpc not found: %FPC% 1>&2
exit /b 1

:end
endlocal
exit /b 0
