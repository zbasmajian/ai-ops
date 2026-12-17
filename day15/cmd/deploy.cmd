@echo off
rem deploy.cmd: the Command Prompt version of tools/deploy.sh (Day 15).
rem Asks the policy engine whether this deploy is allowed, then deploys with kubectl.
rem
rem   deploy.cmd IMAGE [--service NAME] [--namespace NS] [--dry-run]
rem
rem Inputs it gathers (each can be overridden with an environment variable, for tests):
rem   coverage         reports\coverage.xml or reports\jacoco.xml        (override: COVERAGE)
rem   vulnerabilities  reports\trivy-image.json or reports\trivy-fs.json (override: VULN_CRITICAL + VULN_HIGH)
rem   clock/timezone   NOW_NS (ns since 1970 UTC) and TIMEZONE (default UTC). Without NOW_NS the
rem                    input has no now_ns and the policy uses the real clock (time.now_ns()).
rem Policy: OPA_URL (an OPA server, e.g. http://localhost:8181), or if unset `opa eval` on
rem POLICY_DIR (default: the course's day-15 policies), in the openpolicyagent/opa:1.0.0 container
rem (or opa.exe if one is installed).
rem Needs: docker, jq (winget install jqlang.jq), curl.exe (built into Windows 10), python for reports.
rem
rem Exit codes: 0 deployed (or allowed in a dry run), 1 denied or deploy failed, 2 usage or missing input.
setlocal

set "IMAGE="
set "SERVICE="
set "NS=apps"
set "DRYRUN=0"
set "OPA_IMAGE=openpolicyagent/opa:1.0.0"
for %%r in ("%~dp0..\..\..") do set "REPO_ROOT=%%~fr"
if not defined POLICY_DIR set "POLICY_DIR=%REPO_ROOT%\day-15-guard-rails-and-opa\policies"
if not defined REPORT_DIR set "REPORT_DIR=reports"

:args
if "%~1"=="" goto checkargs
if /i "%~1"=="--dry-run" (set "DRYRUN=1" & shift & goto args)
if /i "%~1"=="--service" (set "SERVICE=%~2" & shift & shift & goto args)
if /i "%~1"=="--namespace" (set "NS=%~2" & shift & shift & goto args)
if defined IMAGE (echo deploy.cmd: unexpected argument %1 1>&2 & exit /b 2)
set "IMAGE=%~1"
shift
goto args

:checkargs
if not defined IMAGE (echo deploy.cmd: usage: deploy.cmd IMAGE [--service NAME] [--namespace NS] [--dry-run] 1>&2 & exit /b 2)

rem --- service name: last path segment of the image, without the tag or digest -------------------
rem (registry.example:5000/hello-py-app:abc1234 -> hello-py-app)
if defined SERVICE goto coverage
set "LAST=%IMAGE:/= %"
for %%s in (%LAST%) do set "LAST=%%s"
for /f "delims=:@" %%s in ("%LAST%") do set "SERVICE=%%s"

:coverage
if defined COVERAGE goto vulns
for %%f in ("%REPORT_DIR%\coverage.xml" "%REPORT_DIR%\jacoco.xml") do (
  if not defined COVERAGE if exist %%f (
    for /f %%c in ('python "%REPO_ROOT%\tools\coverage_percent.py" %%f') do set "COVERAGE=%%c"
  )
)
if not defined COVERAGE (echo deploy.cmd: no coverage report in %REPORT_DIR% and COVERAGE is not set 1>&2 & exit /b 2)

:vulns
rem The policy's sprintf("%.1f") needs a decimal number: 42 would print as "%!f(int=42)", so send 42.0.
echo %COVERAGE%| findstr "\." >nul || set "COVERAGE=%COVERAGE%.0"
if defined VULN_CRITICAL if defined VULN_HIGH goto clock
for %%f in ("%REPORT_DIR%\trivy-image.json" "%REPORT_DIR%\trivy-fs.json") do (
  if not defined VULN_CRITICAL if exist %%f (
    for /f %%n in ('jq "[.Results[]?.Vulnerabilities[]? | select(.Severity == \"CRITICAL\")] | length" %%f') do set "VULN_CRITICAL=%%n"
    for /f %%n in ('jq "[.Results[]?.Vulnerabilities[]? | select(.Severity == \"HIGH\")] | length" %%f') do set "VULN_HIGH=%%n"
  )
)
if not defined VULN_CRITICAL (echo deploy.cmd: no vulnerability report in %REPORT_DIR% and VULN_CRITICAL/VULN_HIGH are not set 1>&2 & exit /b 2)
if not defined VULN_HIGH (echo deploy.cmd: no vulnerability report in %REPORT_DIR% and VULN_CRITICAL/VULN_HIGH are not set 1>&2 & exit /b 2)

:clock
if not defined TIMEZONE set "TIMEZONE=UTC"
set "NOW_PART="
if defined NOW_NS set "NOW_PART=,"now_ns":%NOW_NS%"

rem --- the input document, written to a temp file (no JSON on any command line) ------------------
set "WORK=%TEMP%\deploy-cmd-%RANDOM%"
mkdir "%WORK%"
> "%WORK%\input.json" echo {"service":"%SERVICE%","image":"%IMAGE%","coverage":%COVERAGE%,"vulnerabilities":{"critical":%VULN_CRITICAL%,"high":%VULN_HIGH%},"timezone":"%TIMEZONE%"%NOW_PART%}
set /p INPUT_JSON=<"%WORK%\input.json"
echo deploy.cmd: asking the policy about: %INPUT_JSON%

rem --- ask the policy ------------------------------------------------------------------------------
if not defined OPA_URL goto local
> "%WORK%\body.json" echo {"input": %INPUT_JSON%}
curl.exe -s -f -X POST -H "Content-Type: application/json" --data-binary "@%WORK%\body.json" "%OPA_URL%/v1/data/deploy/decision" > "%WORK%\answer.json"
if errorlevel 1 (echo deploy.cmd: could not reach the policy server at %OPA_URL% 1>&2 & rmdir /s /q "%WORK%" & exit /b 2)
jq ".result" "%WORK%\answer.json" > "%WORK%\decision.json"
goto decide

:local
rem --ignore: the course folder also holds sample-input-*.json, which OPA would load as data and fail on (merge error)
where opa.exe >nul 2>nul
if errorlevel 1 (
  docker run --rm -i -v "%POLICY_DIR%:/policies:ro" %OPA_IMAGE% eval --format json --ignore sample-input-* -d /policies --stdin-input data.deploy.decision < "%WORK%\input.json" > "%WORK%\answer.json"
) else (
  opa.exe eval --format json --ignore sample-input-* -d "%POLICY_DIR%" --stdin-input data.deploy.decision < "%WORK%\input.json" > "%WORK%\answer.json"
)
jq ".result[0].expressions[0].value" "%WORK%\answer.json" > "%WORK%\decision.json"

:decide
set "ALLOW="
for /f %%a in ('jq -r ".allow" "%WORK%\decision.json"') do set "ALLOW=%%a"
if not defined ALLOW (echo deploy.cmd: the policy returned no decision ^(is the package named deploy?^) 1>&2 & rmdir /s /q "%WORK%" & exit /b 2)
if "%ALLOW%"=="null" (echo deploy.cmd: the policy returned no decision ^(is the package named deploy?^) 1>&2 & rmdir /s /q "%WORK%" & exit /b 2)

if not "%ALLOW%"=="true" (
  echo deploy.cmd: DENIED
  for /f "delims=" %%r in ('jq -r ".reasons[]" "%WORK%\decision.json"') do echo   - %%r
  rmdir /s /q "%WORK%"
  exit /b 1
)
rmdir /s /q "%WORK%"

echo deploy.cmd: ALLOWED
echo + kubectl -n %NS% set image deploy/%SERVICE% %SERVICE%=%IMAGE%
if "%DRYRUN%"=="1" (echo deploy.cmd: dry run, not deploying& exit /b 0)
kubectl -n %NS% set image deploy/%SERVICE% %SERVICE%=%IMAGE%
if errorlevel 1 exit /b 1
kubectl -n %NS% rollout status deploy/%SERVICE% --timeout=180s
if errorlevel 1 exit /b 1
exit /b 0
