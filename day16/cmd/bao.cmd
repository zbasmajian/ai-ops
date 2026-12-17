@echo off
rem bao.cmd: run the OpenBao CLI inside the pod openbao-0, with the dev root token.
rem   bao kv get -field=username secret/hello-app/db
rem   bao policy write hello-app - < day-16-secrets-management-openbao\openbao\policy-hello-app.hcl
rem -i passes stdin through, so "- < FILE" works. Dev mode only: the token is literally "root".
kubectl -n openbao exec -i openbao-0 -- env BAO_TOKEN=root BAO_ADDR=http://127.0.0.1:8200 bao %*
exit /b %ERRORLEVEL%
