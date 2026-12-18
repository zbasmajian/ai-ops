@echo off
rem watch-hpa.cmd: the HPA line every 15 seconds, with the time in front (the course's "watch").
rem   watch-hpa                 watches hpa-demo in namespace apps
rem   watch-hpa NAME NAMESPACE  another one
rem Ctrl+C, then Y, to stop.
rem Each pass through the goto loop is read again by cmd, so %time% is the time NOW
rem (inside a one-line "for /l" loop it would be the same time on every line).
setlocal
set "HPA=%~1"
if not defined HPA set "HPA=hpa-demo"
set "NS=%~2"
if not defined NS set "NS=apps"
:loop
for /f "delims=" %%l in ('kubectl -n %NS% get hpa %HPA% --no-headers') do echo %time:~0,8%  %%l
ping -n 16 127.0.0.1 > nul
goto loop
