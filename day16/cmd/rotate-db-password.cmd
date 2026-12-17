@echo off
rem rotate-db-password.cmd: cmd version of day-16-secrets-management-openbao/openbao/rotate-db-password.sh.
rem
rem Rotate the hello-app database password: change it in Postgres, then in OpenBao.
rem The new value is generated from /dev/urandom inside the OpenBao pod, printed nowhere,
rem kept only in a variable of this script (gone when it ends), Postgres and OpenBao.
rem Real systems avoid the brief window where the two disagree with two alternating users
rem or dynamic credentials (see TUTORIAL.md and homework Exercise 5).
rem
rem   rotate-db-password.cmd
setlocal
set "NEWPW="

rem 24 random letters and digits: safe inside SQL quotes and on a command line.
for /f %%p in ('kubectl -n openbao exec openbao-0 -- sh -c "LC_ALL=C tr -dc A-Za-z0-9 < /dev/urandom | head -c 24"') do set "NEWPW=%%p"
if not defined NEWPW (
  echo could not generate a password ^(is openbao-0 running?^) 1>&2
  exit /b 1
)

rem 1. Postgres first: from now on, logins with the old password fail.
kubectl -n data exec postgres-0 -- psql -U app -d app -v ON_ERROR_STOP=1 -c "ALTER USER app WITH PASSWORD '%NEWPW%';" > nul
if errorlevel 1 (
  echo changing the password in Postgres failed 1>&2
  exit /b 1
)

rem 2. Then OpenBao: ESO copies it into the db-credentials Secret at its next refresh.
kubectl -n openbao exec openbao-0 -- env BAO_TOKEN=root BAO_ADDR=http://127.0.0.1:8200 bao kv put secret/hello-app/db username=app password=%NEWPW% > nul
if errorlevel 1 (
  echo writing the password to OpenBao failed ^(Postgres already has the new one!^) 1>&2
  exit /b 1
)

set "NEWPW="
echo rotated at %TIME:~0,8% (local time): Postgres and OpenBao now hold the new password.
exit /b 0
