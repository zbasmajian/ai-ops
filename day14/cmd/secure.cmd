@echo off
rem secure.cmd: the Command Prompt version of the "secure" step of tools/build.sh (Day 14).
rem
rem   secure.cmd [--dir DIR] [--report-dir reports] [--severity HIGH,CRITICAL] [--dry-run]
rem
rem Runs the same two scanners as build.sh's step_secure, with the same flags:
rem   1. gitleaks detect: secrets in the git HISTORY of DIR (every commit; untracked files are not scanned)
rem   2. trivy fs --scanners vuln,secret: vulnerable dependencies + secrets in the files on disk now
rem gitleaks runs in the zricethezav/gitleaks container. trivy runs from trivy.exe if it is installed
rem (Day 8), else in the aquasec/trivy container.
rem gitleaks picks up .gitleaks.toml and .gitleaksignore from the root of DIR by itself.
rem
rem Exit codes: 0 both scanners clean, 1 a scanner found something, 2 usage error.
setlocal

set "DIR=."
set "REPORT_DIR=reports"
set "SEVERITY=HIGH,CRITICAL"
set "DRYRUN=0"
set "GITLEAKS_IMAGE=zricethezav/gitleaks:v8.21.2"
set "TRIVY_IMAGE=aquasec/trivy:0.58.1"

:args
if "%~1"=="" goto start
if /i "%~1"=="--dry-run" (set "DRYRUN=1" & shift & goto args)
if /i "%~1"=="--dir" (set "DIR=%~2" & shift & shift & goto args)
if /i "%~1"=="--report-dir" (set "REPORT_DIR=%~2" & shift & shift & goto args)
if /i "%~1"=="--severity" (set "SEVERITY=%~2" & shift & shift & goto args)
echo secure.cmd: unknown option %1 1>&2
exit /b 2

:start
pushd "%DIR%" 2>nul || (echo secure.cmd: cannot enter %DIR% 1>&2 & exit /b 2)
set "SRC=%CD%"
popd
echo secure.cmd: dir=%SRC% reports=%REPORT_DIR% dry-run=%DRYRUN%
if "%DRYRUN%"=="0" if not exist "%SRC%\%REPORT_DIR%" mkdir "%SRC%\%REPORT_DIR%"

set "FAILED=0"

echo.
echo ==^> gitleaks (git history)
set GL=docker run --rm -v "%SRC%:/repo" %GITLEAKS_IMAGE% detect --source /repo --redact --no-banner --exit-code 1 --report-format json --report-path /repo/%REPORT_DIR%/gitleaks.json
echo + %GL%
if "%DRYRUN%"=="0" (
  %GL%
  if errorlevel 1 set "FAILED=1"
)

echo.
echo ==^> trivy fs (files on disk)
where trivy >nul 2>nul
if errorlevel 1 (
  set TV=docker run --rm -v "%SRC%:/src" -v trivy-cache:/root/.cache %TRIVY_IMAGE% fs --timeout 20m --scanners vuln,secret --severity %SEVERITY% --exit-code 1 --format json --output /src/%REPORT_DIR%/trivy-fs.json /src
) else (
  set TV=trivy fs --timeout 20m --scanners vuln,secret --severity %SEVERITY% --exit-code 1 --format json --output "%SRC%\%REPORT_DIR%\trivy-fs.json" "%SRC%"
)
echo + %TV%
if "%DRYRUN%"=="0" (
  %TV%
  if errorlevel 1 set "FAILED=1"
)

if "%FAILED%"=="1" (
  echo secure.cmd: secure step found problems; see %REPORT_DIR%\gitleaks.json and %REPORT_DIR%\trivy-fs.json 1>&2
  exit /b 1
)
echo.
echo ==^> done: secure succeeded
exit /b 0
