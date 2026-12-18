@echo off
rem k6-loop.cmd: run Day 18's loop.js again and again, so the dashboards always have fresh data
rem (Day 19, Step 5a). Stop with Ctrl+C, then Y.
rem   k6-loop                 5 requests/s, 10-minute rounds, through Traefik to shop.localhost
rem   k6-loop 3 15            3 requests/s, 15-minute rounds
rem A fixed version of the course's k6-in-cluster\loop.ps1 and loop.sh: their path to loop.js
rem ("..\..\monitoring\k6") points to a folder that doesn't exist; loop.js is in Day 18's folder.
rem Uses k6 if it's installed, otherwise the grafana/k6 Docker image.
setlocal
set "RATE=%~1"
if not defined RATE set "RATE=5"
set "MINUTES=%~2"
if not defined MINUTES set "MINUTES=10"
set "K6DIR=%~dp0..\..\..\day-18-monitoring-your-kubernetes-cluster\monitoring\k6"
if not exist "%K6DIR%\loop.js" (echo loop.js not found in %K6DIR% & exit /b 1)
pushd "%K6DIR%"
:round
where k6 >nul 2>nul
if errorlevel 1 (
  echo %time:~0,8% starting k6 round: %RATE%/s for %MINUTES%m ^(docker^)
  docker run --rm -i -v "%CD%:/scripts" grafana/k6 run -q -e RATE=%RATE% -e DURATION=%MINUTES%m -e BASE_URL=http://host.docker.internal:8080 -e HOST_HEADER=shop.localhost /scripts/loop.js
) else (
  echo %time:~0,8% starting k6 round: %RATE%/s for %MINUTES%m ^(local k6^)
  k6 run -q -e RATE=%RATE% -e DURATION=%MINUTES%m -e BASE_URL=http://shop.localhost:8080 loop.js
)
if errorlevel 1 echo k6 exited with %ERRORLEVEL% (a threshold failed?); continuing
goto round
