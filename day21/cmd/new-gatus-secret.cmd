@echo off
rem new-gatus-secret.cmd: create the Secret gatus-keep (Day 21, Step 7) for cmd.exe. Prints no secret.
rem Gatus posts its alerts to Keep with the "webhook" API key that Day 20's new-keep-secrets.cmd made.
rem That key is KEEP_GATUS_API_KEY in the Secret keep/keep-auth; it is copied, decoded, into
rem gatus/gatus-keep under the name KEEP_API_KEY (the env var gatus.yaml reads).
rem Safe to run again: it updates the Secret (apply), it doesn't fail because it already exists.
setlocal
for /f "delims=" %%k in ('kubectl -n keep get secret keep-auth -o go-template^="{{.data.KEEP_GATUS_API_KEY | base64decode}}"') do set "GATUS_KEY=%%k"
if not defined GATUS_KEY (echo could not read KEEP_GATUS_API_KEY from the Secret keep/keep-auth: is Day 20's Keep installed? & exit /b 1)
kubectl create namespace gatus --dry-run=client -o yaml | kubectl apply -f -
if errorlevel 1 exit /b 1
kubectl -n gatus create secret generic gatus-keep --from-literal=KEEP_API_KEY=%GATUS_KEY% --dry-run=client -o yaml | kubectl apply -f -
if errorlevel 1 exit /b 1
echo Secret gatus/gatus-keep created (key KEEP_API_KEY, not shown).
exit /b 0
