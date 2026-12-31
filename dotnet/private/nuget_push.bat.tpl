@echo off
SETLOCAL ENABLEEXTENSIONS
SETLOCAL ENABLEDELAYEDEXPANSION

rem Pushes the packages of a `nuget_push` target with `dotnet nuget push`.
rem See nuget_push.sh.tpl for what the arguments and environment mean. On
rem Windows an explicit source or key has to be spelled `--source <feed>`
rem and `--api-key <key>`, as separate words.

rem Usage of rlocation function:
rem        call :rlocation <runfile_path> <abs_path>
rem        The rlocation function maps the given <runfile_path> to its absolute
rem        path and stores the result in a variable named <abs_path>.
rem        This function fails if the <runfile_path> is neither in the
rem        manifest nor in the runfiles directory.
:: Start of rlocation
goto :rlocation_end
:rlocation
if "%~2" equ "" (
  echo>&2 ERROR: Expected two arguments for rlocation function.
  exit 1
)
set "runfile_path=%~1"
if "%RUNFILES_MANIFEST_ONLY%" neq "1" goto :rlocation_dir
rem Inside blocks, paths are quoted or expanded late, so that a `)` in one
rem cannot end the block.
if exist "%RUNFILES_DIR%" (
  set "RUNFILES_MANIFEST_FILE=!RUNFILES_DIR!_manifest"
)
if "%RUNFILES_MANIFEST_FILE%" equ "" (
  set "RUNFILES_MANIFEST_FILE=%~f0.runfiles\MANIFEST"
)
if not exist "%RUNFILES_MANIFEST_FILE%" (
  set "RUNFILES_MANIFEST_FILE=%~f0.runfiles_manifest"
)
set "MF=%RUNFILES_MANIFEST_FILE:/=\%"
if not exist "%MF%" goto :rlocation_dir
set abs_path=
rem A manifest line is the runfiles path, a space, then the absolute path, which
rem can contain spaces itself: split at the first space only.
for /F "tokens=1* usebackq" %%i in (`%SYSTEMROOT%\system32\findstr.exe /b /l /c:"!runfile_path! " "%MF%"`) do (
  set "abs_path=%%j"
)
if "!abs_path!" equ "" (
  echo>&2 ERROR: !runfile_path! not found in runfiles manifest
  exit 1
)
rem The manifest of a launcher that was copied with its runfiles still has the
rem old paths. If they are gone, the copied directory is used.
if not exist "!abs_path!" (
  if defined RUNFILES_DIR if exist "!RUNFILES_DIR!\!runfile_path:/=\!" goto :rlocation_dir
  if exist "%~f0.runfiles\!runfile_path:/=\!" (
    set RUNFILES_DIR=
    goto :rlocation_dir
  )
)
set "%~2=!abs_path!"
exit /b 0
rem Without a usable manifest the runfiles are in a directory. The environment
rem then says so to the program as well.
:rlocation_dir
set RUNFILES_MANIFEST_ONLY=
set RUNFILES_MANIFEST_FILE=
if not exist "!RUNFILES_DIR!" set "RUNFILES_DIR=%~f0.runfiles"
for %%F in ("!RUNFILES_DIR!/!runfile_path!") do set "abs_path=%%~fF"
if not exist "!abs_path!" (
  echo>&2 ERROR: !runfile_path! not found in !RUNFILES_DIR!
  exit 1
)
set "%~2=!abs_path!"
exit /b 0
:rlocation_end
:: End of rlocation

set RUNFILES_MANIFEST_ONLY=1
set DOTNET_MULTILEVEL_LOOKUP=false
set DOTNET_NOLOGO=1
set DOTNET_CLI_TELEMETRY_OPTOUT=1
set DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1
set DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE=1
rem USERPROFILE and DOTNET_CLI_HOME stay as they are, so the user's NuGet.Config applies.

call :rlocation "TEMPLATED_dotnet" dotnet_executable
for %%F in ("!dotnet_executable!") do set "DOTNET_ROOT=%%~dpF"

rem Quoted, so that the characters cmd treats specially in a URL stay literal.
set "source_from_target=TEMPLATED_source"
set config_file=TEMPLATED_config_file

set has_source=0
set has_api_key=0
set has_symbol_api_key=0
for %%a in (%*) do (
  if /I "%%~a"=="--source" set has_source=1
  if /I "%%~a"=="-s" set has_source=1
  if /I "%%~a"=="--api-key" set has_api_key=1
  if /I "%%~a"=="-k" set has_api_key=1
  if /I "%%~a"=="--symbol-api-key" set has_symbol_api_key=1
  if /I "%%~a"=="-sk" set has_symbol_api_key=1
)

set args=
if "!has_source!"=="0" (
  if "!source_from_target!"=="" goto :no_source
  set args=--source "!source_from_target!"
)
if not "!config_file!"=="" (
  call :rlocation "!config_file!" config_path
  set args=!args! --configfile "!config_path!"
)

rem Kept out of `args`, so that a dry run prints the variables' names, not the keys.
set key_args=
set shown_keys=
if "!has_api_key!"=="0" if defined NUGET_API_KEY (
  set key_args=--api-key "!NUGET_API_KEY!"
  set shown_keys=--api-key "%%NUGET_API_KEY%%"
)
if "!has_symbol_api_key!"=="0" if defined NUGET_SYMBOL_API_KEY (
  set key_args=!key_args! --symbol-api-key "!NUGET_SYMBOL_API_KEY!"
  set shown_keys=!shown_keys! --symbol-api-key "%%NUGET_SYMBOL_API_KEY%%"
)

rem Resolved before changing directory; the results are absolute.
set count=0
for %%p in (TEMPLATED_packages) do (
  call :rlocation "%%~p" package_!count!
  set /a count+=1
)

if defined BUILD_WORKING_DIRECTORY cd /d "%BUILD_WORKING_DIRECTORY%"

set /a last=count-1
for /L %%i in (0,1,!last!) do (
  if defined RULES_DOTNET_NUGET_PUSH_DRY_RUN (
    echo "!dotnet_executable!" nuget push "!package_%%i!" TEMPLATED_push_args !args! %* !shown_keys!
  ) else (
    "!dotnet_executable!" nuget push "!package_%%i!" TEMPLATED_push_args !args! %* !key_args!
    if errorlevel 1 (
      set failed=!errorlevel!
      goto :push_failed
    )
  )
)
exit /b 0

rem Every failure exits here, outside all blocks: an `exit /b` inside one does
rem not become the exit code of `cmd /c`, which is how the launcher runs.
:no_source
echo>&2 nuget_push: no package source. Set `source` on the target or pass --source ^<feed^>.
exit /b 1

:push_failed
exit /b !failed!
