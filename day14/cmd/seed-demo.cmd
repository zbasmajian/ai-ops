@echo off
rem seed-demo.cmd: Command Prompt version of day-14-secrets-detection/secrets/seed-demo.sh.
rem
rem Creates a throwaway git repository that contains FAKE secrets, so scanners have something to find.
rem Three commits: README -> config.py with hard-coded credentials -> config.py reading the environment.
rem The current files end up clean, but the secrets stay in the history.
rem
rem   seed-demo.cmd [--target DIR] [--realistic]
rem
rem --target     where to create it (default: %USERPROFILE%\scratch\secrets-demo). It must not exist yet.
rem --realistic  use freshly generated fake values instead of the course's ones. The course's values
rem              contain "EXAMPLE" and "demo", which gitleaks 8.21.2 and trivy deliberately ignore
rem              (TUTORIAL.md Step 3). The generated ones look like real keys, so scanners fire.
rem None of the values is a real credential.
setlocal

set "TARGET=%USERPROFILE%\scratch\secrets-demo"
set "REALISTIC=0"

:args
if "%~1"=="" goto start
if /i "%~1"=="--realistic" (set "REALISTIC=1" & shift & goto args)
if /i "%~1"=="--target" (set "TARGET=%~2" & shift & shift & goto args)
echo seed-demo.cmd: unknown option %1 1>&2
exit /b 2

:start
if exist "%TARGET%" (
  echo seed-demo.cmd: %TARGET% already exists; remove it first 1>&2
  exit /b 2
)

if "%REALISTIC%"=="1" goto realistic
set "AWS_ID=AKIAIOSFODNN7EXAMPLE"
set "AWS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
set "DB_PW=Sup3rS3cret-demo-password!"
set "API_KEY=k8s-demo-4f9a7c1e2b6d8035a1c4e7f90b2d6a38"
goto seed

:realistic
call :random ABCDEFGHIJKLMNOPQRSTUVWXYZ234567 32 16 AWS_ID
set "AWS_ID=AKIA%AWS_ID%"
call :random ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 62 40 AWS_KEY
call :random ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 62 20 DB_PW
call :random 0123456789abcdef 16 32 API_KEY

:seed
mkdir "%TARGET%\app" || exit /b 1
pushd "%TARGET%"
git init -q -b main
git config user.email student@example.com
git config user.name Student
rem echo writes Windows (CRLF) line endings; autocrlf=true makes git store them as LF, like the Bash script.
git config core.autocrlf true

echo # Secrets demo (fake values only)> README.md
git add README.md
git commit -q -m "Add README"

> app\config.py echo import os
>>app\config.py echo.
>>app\config.py echo # Oops: credentials pasted straight into the source file.
>>app\config.py echo AWS_ACCESS_KEY_ID = "%AWS_ID%"
>>app\config.py echo AWS_SECRET_ACCESS_KEY = "%AWS_KEY%"
>>app\config.py echo DB_PASSWORD = "%DB_PW%"
>>app\config.py echo api_key = "%API_KEY%"
git add app/config.py
git commit -q -m "Add application config"

> app\config.py echo import os
>>app\config.py echo.
>>app\config.py echo AWS_ACCESS_KEY_ID = os.environ["AWS_ACCESS_KEY_ID"]
>>app\config.py echo AWS_SECRET_ACCESS_KEY = os.environ["AWS_SECRET_ACCESS_KEY"]
>>app\config.py echo DB_PASSWORD = os.environ["DB_PASSWORD"]
>>app\config.py echo api_key = os.environ["API_KEY"]
git add app/config.py
git commit -q -m "Read credentials from the environment instead"
if errorlevel 1 (popd & echo seed-demo.cmd: git commit failed 1>&2 & exit /b 1)
popd

echo Created %TARGET% with 3 commits.
echo The current files are clean, but the secrets are still in the history (git log -p).
exit /b 0

rem :random ALPHABET ALPHABET_LENGTH LENGTH OUTVAR: a random string (fake values only, %RANDOM% is not crypto).
:random
setlocal EnableDelayedExpansion
set "a=%~1"
set "s="
for /l %%i in (1,1,%~3) do (
  set /a "n=!random! %% %~2"
  for %%n in (!n!) do set "s=!s!!a:~%%n,1!"
)
endlocal & set "%~4=%s%"
exit /b 0
