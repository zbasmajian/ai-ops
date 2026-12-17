@echo off
rem new-db-secret.cmd: store a NEW random password for hello-app in OpenBao (secret/hello-app/db).
rem The password is made inside the OpenBao pod from /dev/urandom and never reaches this window.
rem Use it once in Step 2. (For a running Postgres use rotate-db-password.cmd, which changes both.)
setlocal
kubectl -n openbao exec openbao-0 -- sh -c "BAO_TOKEN=root BAO_ADDR=http://127.0.0.1:8200 bao kv put secret/hello-app/db username=app password=$(LC_ALL=C tr -dc A-Za-z0-9 < /dev/urandom | head -c 24) > /dev/null"
if errorlevel 1 (
  echo writing the secret to OpenBao failed 1>&2
  exit /b 1
)
echo stored secret/hello-app/db: username=app, password=24 random letters/digits (not shown)
exit /b 0
