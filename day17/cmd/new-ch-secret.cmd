@echo off
rem new-ch-secret.cmd: create the Secret observability/clickhouse-credentials with a random password.
rem 18 random bytes from /dev/urandom as 36 hex characters (letters and digits only: no quoting trouble).
rem They are made inside the kind node container, kept only in a variable of this script (gone when it
rem ends) and in the Secret. Nothing is printed. Run it ONCE, before ClickHouse first starts (Step 1).
setlocal
set "CH_PW="
for /f %%p in ('docker exec ai-ops-training-control-plane sh -c "head -c 18 /dev/urandom | od -An -tx1 | tr -d ' \n'"') do set "CH_PW=%%p"
if not defined CH_PW (
  echo could not generate a password ^(is the kind cluster running?^) 1>&2
  exit /b 1
)
kubectl -n observability create secret generic clickhouse-credentials --from-literal=password=%CH_PW%
set "RC=%ERRORLEVEL%"
set "CH_PW="
exit /b %RC%
