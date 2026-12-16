@echo off
rem gitleaks.cmd: run gitleaks from its container on the CURRENT folder, as if it were installed.
rem   gitleaks detect --source . --redact -v
rem Put this folder on PATH once per Command Prompt window:
rem   set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day14\cmd
rem %CD% is read when you RUN the command, so it always mounts the folder you are in.
docker run --rm -v "%CD%:/repo" -w /repo zricethezav/gitleaks:v8.21.2 %*
exit /b %ERRORLEVEL%
