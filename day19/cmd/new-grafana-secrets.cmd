@echo off
rem new-grafana-secrets.cmd: the two Secrets Grafana needs (Day 19, Step 1), printing no password.
rem   grafana-admin       admin-user=admin, admin-password=<24 random letters and digits>
rem   grafana-clickhouse  CLICKHOUSE_PASSWORD=<copied from Day 17's Secret clickhouse-credentials>
rem The random password comes from /dev/urandom in the kind node container (cmd's %RANDOM% is not
rem for passwords). Read it later, when you need to log in, with:
rem   kubectl -n grafana get secret grafana-admin -o go-template="{{index .data \"admin-password\" | base64decode}}"
setlocal
for /f %%p in ('docker exec ai-ops-training-control-plane sh -c "LC_ALL=C tr -dc A-Za-z0-9 < /dev/urandom | head -c 24"') do set "GF_PW=%%p"
if not defined GF_PW (echo could not generate a password & exit /b 1)
kubectl -n grafana create secret generic grafana-admin --from-literal=admin-user=admin --from-literal=admin-password=%GF_PW%
if errorlevel 1 exit /b 1
set "GF_PW="

for /f %%p in ('kubectl -n observability get secret clickhouse-credentials -o go-template^="{{.data.password | base64decode}}"') do set "CH_PW=%%p"
if not defined CH_PW (echo could not read Day 17's Secret clickhouse-credentials & exit /b 1)
kubectl -n grafana create secret generic grafana-clickhouse --from-literal=CLICKHOUSE_PASSWORD=%CH_PW%
set "RC=%ERRORLEVEL%"
set "CH_PW="
exit /b %RC%
