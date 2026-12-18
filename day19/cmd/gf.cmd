@echo off
rem gf.cmd: call Grafana's HTTP API as admin (Day 19). The password is read from the Secret
rem grafana-admin inside this script and is never typed or printed.
rem   gf /api/health
rem   gf "/api/search?type=dash-db"                  a path with ? or & : in double quotes
rem   gf "/api/search?type=dash-db" | jq -r ".[] | [.folderTitle, .title, .uid] | @tsv"
rem   gf /api/ds/query -X POST -H "Content-Type: application/json" --data-binary @query.json
rem Everything after the path is passed to curl.exe as it is.
setlocal
for /f %%p in ('kubectl -n grafana get secret grafana-admin -o go-template^="{{index .data \"admin-password\" | base64decode}}"') do set "GF_PW=%%p"
if not defined GF_PW (echo could not read the Secret grafana-admin & exit /b 1)
set "P=%~1"
shift
set "REST="
:more
if "%~1"=="" goto run
set REST=%REST% %1
shift
goto more
:run
curl.exe -s -u admin:%GF_PW% "http://grafana.localhost:8080%P%"%REST%
exit /b %ERRORLEVEL%
