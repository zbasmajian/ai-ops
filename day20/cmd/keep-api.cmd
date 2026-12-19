@echo off
rem keep-api.cmd: call Keep's HTTP API with the admin API key (Day 20). The key is read from the
rem Secret keep-auth inside this script and is never typed or printed.
rem   keep-api /workflows
rem   keep-api "/alerts?limit=20"                        a path with ? or & : in double quotes
rem   keep-api /alerts | jq -r ".[] | [.status, .severity, .name] | @tsv"
rem Everything after the path is passed to curl.exe as it is (-X POST, -H ..., --data-binary @file).
rem /v2 is the Ingress path to Keep's backend; Traefik strips it before the request reaches Keep.
setlocal
for /f "delims=" %%k in ('kubectl -n keep get secret keep-auth -o go-template^="{{.data.KEEP_DEFAULT_API_KEYS | base64decode}}"') do set "KEYS=%%k"
if not defined KEYS (echo could not read the Secret keep-auth & exit /b 1)
rem KEYS = gatus:webhook:KEY1,admin-cli:admin:KEY2 -> the 2nd entry, its 3rd field
for /f "tokens=2 delims=," %%a in ("%KEYS%") do set "ADMIN=%%a"
for /f "tokens=3 delims=:" %%b in ("%ADMIN%") do set "KEY=%%b"
set "P=%~1"
shift
set "REST="
:more
if "%~1"=="" goto run
set REST=%REST% %1
shift
goto more
:run
curl.exe -s -H "X-API-KEY: %KEY%" "http://keep.localhost:8080/v2%P%"%REST%
exit /b %ERRORLEVEL%
