@echo off
rem watch-apps.cmd: homework Exercise 2/3. Every 2 seconds, call /greetings on both apps and print
rem one line with the time and both HTTP status codes. Marks every status change with "<- changed",
rem so the "first 200 again" moment is easy to find. Stop with Ctrl+C.
rem
rem   watch-apps.cmd                                   only on screen
rem   watch-apps.cmd %USERPROFILE%\day16-timeline.txt  on screen AND appended to that file
setlocal EnableDelayedExpansion
set "LOG=%~1"
set "URL_FILE=http://hello-py-secrets.localhost:8080/greetings"
set "URL_ENV=http://hello-py-env.localhost:8080/greetings"
set "LAST_FILE="
set "LAST_ENV="

:loop
set "CODE_FILE=000"
set "CODE_ENV=000"
rem curl.exe resolves *.localhost by itself; -m 5 = give up after 5 s; 000 = no answer at all.
for /f %%c in ('curl.exe -s -o NUL -m 5 -w "%%{http_code}" %URL_FILE%') do set "CODE_FILE=%%c"
for /f %%c in ('curl.exe -s -o NUL -m 5 -w "%%{http_code}" %URL_ENV%') do set "CODE_ENV=%%c"

set "MARK_FILE="
set "MARK_ENV="
if defined LAST_FILE if not "!LAST_FILE!"=="!CODE_FILE!" set "MARK_FILE= <- changed"
if defined LAST_ENV if not "!LAST_ENV!"=="!CODE_ENV!" set "MARK_ENV= <- changed"
set "LAST_FILE=!CODE_FILE!"
set "LAST_ENV=!CODE_ENV!"

set "NOW=!TIME:~0,8!"
set "LINE=!NOW!  secrets(file)=!CODE_FILE!!MARK_FILE!   env=!CODE_ENV!!MARK_ENV!"
echo !LINE!
if defined LOG >> "!LOG!" echo !LINE!

rem Wait 2 seconds. ping works even when output is redirected (timeout /t does not).
ping -n 3 127.0.0.1 > nul
goto loop
