@echo off
rem new-keep-secrets.cmd: the three Secrets Keep needs (Day 20, Step 2), for cmd.exe. Prints no secret.
rem The course's create-secrets.sh / create-secrets.ps1, rewritten: same Secrets, same keys.
rem   keep-auth       AUTH_TYPE, KEEP_JWT_SECRET, KEEP_DEFAULT_USERNAME, KEEP_DEFAULT_PASSWORD,
rem                   KEEP_DEFAULT_API_KEYS (gatus:webhook:KEY1,admin-cli:admin:KEY2), KEEP_GATUS_API_KEY
rem   keep-ui         AUTH_TYPE, NEXTAUTH_SECRET
rem   keep-providers  KEEP_PROVIDERS = JSON with the ClickHouse, Mailpit and echo-sink connections
rem Random values: hex from /dev/urandom in the kind node container (cmd's %RANDOM% is not for secrets).
rem Re-running REPLACES every value (new passwords, new API keys). Run it once, on purpose.
setlocal
set "CTX=--context kind-ai-ops-training"
kubectl %CTX% create namespace keep --dry-run=client -o yaml | kubectl %CTX% apply -f -
if errorlevel 1 exit /b 1

call :hex 12 ADMIN_PW || exit /b 1
call :hex 32 JWT || exit /b 1
call :hex 32 NEXTAUTH || exit /b 1
call :hex 24 GATUS_KEY || exit /b 1
call :hex 24 ADMIN_KEY || exit /b 1
for /f %%p in ('kubectl %CTX% -n observability get secret clickhouse-credentials -o go-template^="{{.data.password | base64decode}}"') do set "CH_PW=%%p"
if not defined CH_PW (echo could not read Day 17's Secret clickhouse-credentials & exit /b 1)

kubectl %CTX% -n keep create secret generic keep-auth --from-literal=AUTH_TYPE=DB --from-literal=KEEP_JWT_SECRET=%JWT% --from-literal=KEEP_DEFAULT_USERNAME=keep --from-literal=KEEP_DEFAULT_PASSWORD=%ADMIN_PW% --from-literal=KEEP_DEFAULT_API_KEYS=gatus:webhook:%GATUS_KEY%,admin-cli:admin:%ADMIN_KEY% --from-literal=KEEP_GATUS_API_KEY=%GATUS_KEY% --dry-run=client -o yaml | kubectl %CTX% apply -f -
if errorlevel 1 exit /b 1
kubectl %CTX% -n keep create secret generic keep-ui --from-literal=AUTH_TYPE=DB --from-literal=NEXTAUTH_SECRET=%NEXTAUTH% --dry-run=client -o yaml | kubectl %CTX% apply -f -
if errorlevel 1 exit /b 1

rem The providers value is JSON with double quotes in it: as a command-line argument cmd and kubectl
rem would fight over the quotes, so it goes through a file, which is deleted right away.
set "PF=%TEMP%\keep-providers-%RANDOM%%RANDOM%.json"
> "%PF%" echo {"clickhouse-otel": {"type": "clickhouse", "authentication": {"host": "clickhouse.observability", "port": 9000, "username": "otel", "password": "%CH_PW%", "database": "otel", "protocol": "clickhouse"}}, "mailpit": {"type": "smtp", "authentication": {"smtp_server": "mailpit.keep", "smtp_port": 1025, "encryption": "None"}}, "echo-sink": {"type": "webhook", "authentication": {"url": "http://echo-sink.keep", "method": "POST", "verify": false}}}
kubectl %CTX% -n keep create secret generic keep-providers --from-file=KEEP_PROVIDERS="%PF%" --dry-run=client -o yaml | kubectl %CTX% apply -f -
set "RC=%ERRORLEVEL%"
del "%PF%"
if not "%RC%"=="0" exit /b %RC%

echo Secrets created in namespace keep: keep-auth, keep-ui, keep-providers.
echo Admin login: user 'keep'. Show the password with:
echo   kubectl -n keep get secret keep-auth -o go-template="{{.data.KEEP_DEFAULT_PASSWORD | base64decode}}"
exit /b 0

:hex
rem :hex BYTES VARNAME  ->  VARNAME = BYTES random bytes as hex (2 characters per byte)
set "%~2="
for /f %%h in ('docker exec ai-ops-training-control-plane sh -c "head -c %~1 /dev/urandom | od -An -tx1 | tr -d ' \n'"') do set "%~2=%%h"
if not defined %~2 (echo could not generate a random value & exit /b 1)
exit /b 0
