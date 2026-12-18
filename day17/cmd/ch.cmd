@echo off
rem ch.cmd: send SQL to ClickHouse inside the cluster (the course's Bash alias "ch", for cmd.exe).
rem
rem   ch "SELECT version()"                                   a query as one argument, in DOUBLE quotes
rem   ch "SELECT count() FROM otel.otel_logs WHERE ServiceName = 'shop-frontend'"   SQL strings: single quotes
rem   ch < day-17-observability\observability\queries\02-recent-logs.sql            a file, on stdin
rem   ch --param trace_id %TID% < ...\04-logs-for-one-trace.sql                     fills {trace_id:String}
rem   ch --format Vertical "SELECT * FROM otel.otel_logs LIMIT 1"                   one column per line
rem   ch --format TabSeparated "SELECT ..."                                         just the values
rem
rem The SQL reaches clickhouse-client on STDIN, never as an argument of a program. The password never
rem reaches this machine: $CLICKHOUSE_PASSWORD is expanded by the shell INSIDE the pod, where the
rem StatefulSet set it from the Secret. ASCII grid lines, because a Windows console garbles Unicode ones.
setlocal DisableDelayedExpansion
set "FMT=PrettyCompactMonoBlock"
set "PARAMS="
set "SQL="

:args
if "%~1"=="--format" (
  set "FMT=%~2"
  shift & shift
  goto args
)
if "%~1"=="--param" (
  set "PARAMS=%PARAMS% --param_%~2=%~3"
  shift & shift & shift
  goto args
)
rem Anything else is the SQL. Read it while delayed expansion is off, so a "!=" in it survives.
set "SQL=%~1"

set "CMD=exec clickhouse-client --user otel --password $CLICKHOUSE_PASSWORD --database otel --multiquery --format %FMT% --output_format_pretty_grid_charset=ASCII%PARAMS%"

if not defined SQL (
  rem No SQL argument: pass this script's stdin (a "< file.sql") straight through.
  kubectl -n observability exec -i clickhouse-0 -c clickhouse -- sh -c "%CMD%"
  exit /b %ERRORLEVEL%
)

rem SQL as an argument: write it to a temporary file first. !SQL! (delayed expansion) is read
rem after cmd has looked for > < | &, so those characters inside the SQL are safe.
set "TMPSQL=%TEMP%\ch-%RANDOM%%RANDOM%.sql"
setlocal EnableDelayedExpansion
> "%TMPSQL%" echo(!SQL!
endlocal
kubectl -n observability exec -i clickhouse-0 -c clickhouse -- sh -c "%CMD%" < "%TMPSQL%"
set "RC=%ERRORLEVEL%"
del "%TMPSQL%" 2>nul
exit /b %RC%
